//! Do two messages of different lengths look the same on chain?
//!
//! Each test makes real memos with the messaging core, puts them in the same kind of payment
//! request as the app, and lets the app's wallet library build and prove a whole transaction in
//! a test wallet. Then it compares everything in it that is readable by anyone. Nothing is sent
//! and no network is used. Results: note 9 of docs/NOTES-FOR-ZCASH-DEVELOPERS.md.
//!
//! Run it here with `cargo test`. The first build downloads its packages, all of them in the
//! app's or librustzcash's own lock file, and takes some minutes. The app doesn't use this.

use std::{convert::Infallible, num::NonZeroUsize};

use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use zcash_client_backend::{
    data_api::{
        Account, WalletRead,
        testing::{AddressType, FakeCompactOutput, IronwoodFvk, TestBuilder},
        wallet::{ConfirmationsPolicy, input_selection::GreedyInputSelector},
    },
    fees::{DustOutputPolicy, SplitPolicy, StandardFeeRule, zip317::MultiOutputChangeStrategy},
    wallet::OvkPolicy,
};
use zcash_client_sqlite::testing::{BlockCache, db::TestDbFactory};
use zcash_keys::address::UnifiedAddress;
use zcash_primitives::block::BlockHash;
use zcash_protocol::{
    ShieldedPool,
    consensus::{NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::{BalanceError, Zatoshis},
};
use zkw_core::v04::{invite::Identity, session::Inbox};

const T0: u64 = 1_800_000_000;
/// 0.01 ZEC in one note.
const SMALL: &[u64] = &[1_000_000];

/// What anyone can read in a transaction, apart from fields that are random or encrypted.
#[derive(Debug, PartialEq, Eq)]
struct Shape {
    version: String,
    branch: String,
    actions: usize,
    fee: u64,
    transaction_bytes: usize,
    proof_bytes: usize,
    flags: String,
    value_balance: i64,
    lock_time: u32,
    expiry_height: u32,
    only_ironwood: bool,
}

/// Builds the transaction that carries `memos` from a wallet that holds `notes` (zatoshis).
fn shape(notes: &[u64], memos: &[Vec<u8>], amounts: &[u64]) -> Shape {
    // A test chain with every upgrade up to NU8 active, as on mainnet.
    let base = TestBuilder::<(), ()>::DEFAULT_NETWORK;
    let start = base.activation_height(NetworkUpgrade::Sapling).unwrap();
    let mut wallet = TestBuilder::new()
        .with_network(base.activating_through(NetworkUpgrade::Nu8, start).unwrap())
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_account_from_sapling_activation(BlockHash([0; 32]))
        .build();
    let account = wallet.test_account().cloned().unwrap();
    let own_key = IronwoodFvk(wallet.test_account_orchard().unwrap().clone());
    let funds: Vec<_> = notes
        .iter()
        .map(|value| FakeCompactOutput::new(own_key.clone(), AddressType::DefaultExternal, Zatoshis::from_u64(*value).unwrap()))
        .collect();
    let (height, _, _) = wallet.generate_next_block_multi(&funds);
    wallet.scan_cached_blocks(height, 1);
    wallet.generate_and_scan_empty_blocks(10);

    // The payment request, written as `PaymentRequest.uri` in the app writes it.
    let contact = FullViewingKey::from(&SpendingKey::from_bytes([7; 32]).unwrap()).address_at(0u32, Scope::External);
    let address = UnifiedAddress::from_receivers(Some(contact), None, None, None, None).unwrap().encode(wallet.network());
    let mut parts = vec![];
    for (i, memo) in memos.iter().enumerate() {
        assert_eq!(memo.len(), 512);
        let n = if i == 0 { String::new() } else { format!(".{i}") };
        let amount = amounts.get(i).copied().unwrap_or(0);
        let memo = zip321::memo_to_base64(&MemoBytes::from_bytes(memo).unwrap());
        parts.push(format!("address{n}={address}&amount{n}=0.{amount:08}&memo{n}={memo}"));
    }
    let request = zip321::TransactionRequest::from_uri(&format!("zcash:?{}", parts.join("&"))).unwrap();

    // The settings of `zip317_helper` in the SDK's rust/src/lib.rs (checked below).
    let change = MultiOutputChangeStrategy::new(
        StandardFeeRule::Zip317,
        None,
        ShieldedPool::Orchard,
        DustOutputPolicy::default(),
        SplitPolicy::with_min_output_value(NonZeroUsize::new(4).unwrap(), Zatoshis::const_from_u64(1000_0000)),
    );
    let proposal = wallet
        .propose_transfer(account.id(), &GreedyInputSelector::new(), &change, request, ConfirmationsPolicy::default())
        .unwrap();
    let ids = wallet
        .create_proposed_transactions::<Infallible, _, Infallible, _>(account.usk(), OvkPolicy::Sender, &proposal)
        .unwrap();
    assert_eq!(ids.len(), 1, "a message is one transaction");

    let tx = wallet.wallet().get_transaction(ids[0]).unwrap().unwrap();
    let mut raw = vec![];
    tx.write(&mut raw).unwrap();
    let bundle = tx.ironwood_bundle().expect("an Ironwood bundle");
    Shape {
        version: format!("{:?}", tx.version()),
        branch: format!("{:?}", tx.consensus_branch_id()),
        actions: bundle.actions().len(),
        fee: tx.fee_paid(|_| Ok::<_, BalanceError>(None)).unwrap().unwrap().into(),
        transaction_bytes: raw.len(),
        proof_bytes: bundle.authorization().proof().as_ref().len(),
        flags: format!("{:?}", bundle.flags()),
        value_balance: (*bundle.value_balance()).into(),
        lock_time: tx.lock_time(),
        expiry_height: tx.expiry_height().into(),
        only_ironwood: tx.transparent_bundle().is_none()
            && tx.sprout_bundle().is_none()
            && tx.sapling_bundle().is_none()
            && tx.orchard_bundle().is_none(),
    }
}

fn inbox(n: u8) -> Inbox {
    Inbox::new(Identity::from_seed(&[n; 32]).unwrap(), true)
}

/// The memos of a chat's first message with `text` bytes of text.
fn first_message(text: usize) -> Vec<Vec<u8>> {
    let invite = inbox(1).create_invite(&[b'a'; 106], T0).unwrap();
    inbox(2).start_from_invite(&invite, &[b'b'; 106], &vec![b'x'; text], T0 + 60).unwrap().1
}

/// The memos of a later message with `text` bytes of text.
fn message(text: usize) -> Vec<Vec<u8>> {
    let (mut a, mut b) = (inbox(1), inbox(2));
    let invite = a.create_invite(&[b'a'; 106], T0).unwrap();
    let (_, memos) = b.start_from_invite(&invite, &[b'b'; 106], b"hello", T0 + 60).unwrap();
    let contact = memos.iter().filter_map(|memo| a.receive(memo, T0 + 120)).next().unwrap().peer;
    a.send_text(&contact, &vec![b'x'; text], T0 + 200).unwrap()
}

#[test]
fn texts_up_to_362_bytes_make_the_same_transaction() {
    let shortest = shape(SMALL, &message(1), &[]);
    println!("1 to 362 bytes: {shortest:?}");
    assert!(shortest.only_ironwood);
    assert_eq!((shortest.actions, shortest.fee), (2, 2_000));
    assert_eq!(shortest, shape(SMALL, &message(100), &[]));
    assert_eq!(shortest, shape(SMALL, &message(362), &[]));
}

#[test]
fn a_longer_text_shows_its_length_in_steps_of_487_bytes() {
    let two_memos = shape(SMALL, &message(363), &[]);
    println!("363 to 849 bytes: {two_memos:?}");
    assert_eq!((two_memos.actions, two_memos.fee), (3, 3_000));
    assert_eq!(two_memos, shape(SMALL, &message(849), &[]));
    assert_eq!(shape(SMALL, &message(850), &[]).actions, 4);
    let longest = shape(SMALL, &message(4_000), &[]);
    println!("4,000 bytes: {longest:?}");
    assert_eq!((longest.actions, longest.fee), (10, 10_000));
}

#[test]
fn postage_does_not_show_in_a_first_message() {
    let plain = shape(SMALL, &first_message(1), &[]);
    println!("first message, 1 to 318 bytes: {plain:?}");
    assert_eq!((plain.actions, plain.fee), (6, 6_000));
    assert_eq!(plain, shape(SMALL, &first_message(318), &[]));
    // 0.0002 ZEC and 0.001 ZEC, in five equal parts
    assert_eq!(plain, shape(SMALL, &first_message(1), &[4_000; 5]));
    assert_eq!(plain, shape(SMALL, &first_message(1), &[20_000; 5]));
}

/// A known gap: the wallet library splits large change into up to four notes of 0.1 ZEC or more,
/// and each note is an action. If this test fails because the split is gone, good: update note 9.
#[test]
fn a_large_balance_in_few_notes_shows() {
    let notes_and_actions: [(&[u64], usize); 9] = [
        (&[200_000; 5], 2),    // after Prepare: five notes of 0.002 ZEC
        (&[20_000_000], 2),    // one note of 0.2 ZEC
        (&[25_000_000], 3),    // 0.25
        (&[12_500_000; 2], 2), // the same after its first message
        (&[35_000_000], 4),    // 0.35
        (&[50_000_000], 5),    // 0.5
        (&[500_000_000], 5),   // 5
        (&[20_000_000; 4], 2), // four notes of 0.2
        (&[1_200; 10], 5),     // ten notes too small to pay the fee two at a time
    ];
    for (notes, actions) in notes_and_actions {
        let shape = shape(notes, &message(1), &[]);
        println!("{} x {} zatoshis: {} actions, fee {}", notes.len(), notes[0], shape.actions, shape.fee);
        assert_eq!((shape.actions, shape.fee), (actions, 1_000 * actions as u64), "notes {notes:?}");
    }
}

/// This test copies two things from the app's SDK. If the SDK changes, so must this test.
#[test]
fn the_settings_are_still_the_apps() {
    let sdk = include_str!("../../../vendor/zcash-swift-wallet-sdk/rust/src/lib.rs");
    let helper = &sdk[sdk.find("fn zip317_helper").unwrap()..];
    let helper: String = helper[..helper.find("\n}").unwrap()].split_whitespace().collect();
    assert!(helper.contains("SplitPolicy::with_min_output_value(NonZeroUsize::new(4).unwrap(),Zatoshis::const_from_u64(1000_0000),)"));
    assert!(helper.contains("GreedyInputSelector::new()"));

    let pins = |toml: &str| -> Vec<String> {
        toml.lines().filter(|line| line.contains("Zkignal/librustzcash\", rev")).map(str::to_owned).collect()
    };
    let app = pins(include_str!("../../../vendor/zcash-swift-wallet-sdk/Cargo.toml"));
    assert!(!app.is_empty());
    assert_eq!(app, pins(include_str!("../Cargo.toml")));
}
