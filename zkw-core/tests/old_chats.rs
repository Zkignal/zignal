//! Additions to the protocol of builds 1 to 7 (memo version 2), each ported from the Python
//! reference's test of the same name: deleting a chat, ending a chat, and refusing an ML-KEM
//! key that is not in canonical form.

use zkw_core::primitives as p;
use zkw_core::session::{Event, Inbox};
use zkw_core::{Identity, Invite};

const NOW: u64 = 1_790_000_000;
const A_ADDR: &[u8] = b"utest1alice-per-contact-address";
const B_ADDR: &[u8] = b"utest1bob-per-contact-address";

fn inbox(c: u8) -> Inbox {
    Inbox::new(Identity::from_seed(&[c; 32]).unwrap(), NOW)
}
fn deliver(inbox: &mut Inbox, memos: &[Vec<u8>], now: u64) -> Vec<Event> {
    memos.iter().filter_map(|m| inbox.receive(m, now)).collect()
}
/// Alice starts a chat from Bob's invite. Returns (alice, bob, the first message's memos).
fn pair() -> (Inbox, Inbox, Vec<Vec<u8>>) {
    let (mut alice, mut bob) = (inbox(b'A'), inbox(b'B'));
    let invite = Invite::from_bytes(&bob.create_invite(B_ADDR).to_bytes().unwrap()).unwrap();
    let init = alice.start_from_invite(&invite, A_ADDR, "hello").unwrap();
    assert_eq!(deliver(&mut bob, &init, NOW).len(), 1);
    (alice, bob, init)
}

#[test]
fn deleting_a_chat_erases_its_keys_and_nothing_brings_it_back() {
    let (mut alice, mut bob, init) = pair();
    let (a_id, b_id) = (alice.me.sig_pub(), bob.me.sig_pub());
    assert!(bob.remove_contact(&a_id));
    assert!(bob.sessions.is_empty());
    assert!(!bob.remove_contact(&a_id), "a contact was removed twice");
    // later messages are dropped unread
    let later = alice.sessions.get_mut(&b_id).unwrap().send_text("are you there", NOW + 60).unwrap();
    assert!(deliver(&mut bob, &later, NOW + 60).is_empty());
    // the old first message, read again, doesn't bring the chat back
    assert!(deliver(&mut bob, &init, NOW + 120).is_empty());
    assert!(bob.sessions.is_empty());
    // a new invite starts a new chat
    let invite = Invite::from_bytes(&bob.create_invite(B_ADDR).to_bytes().unwrap()).unwrap();
    let again = alice.start_from_invite(&invite, A_ADDR, "hello again").unwrap();
    assert!(matches!(deliver(&mut bob, &again, NOW + 180).as_slice(), [Event::NewSession { peer, .. }] if *peer == a_id));
}

#[test]
fn ending_a_chat_tells_the_contact_once() {
    let (mut alice, mut bob, _init) = pair();
    let (a_id, b_id) = (alice.me.sig_pub(), bob.me.sig_pub());
    let closing = alice.close_chat(&b_id, NOW + 10).unwrap();
    assert_eq!(closing.len(), 1, "the notice should cost one memo");
    assert!(alice.sessions.is_empty());
    assert!(matches!(deliver(&mut bob, &closing, NOW + 20).as_slice(), [Event::Closed { peer }] if *peer == a_id));
    assert!(deliver(&mut bob, &closing, NOW + 30).is_empty(), "the notice was shown twice");
    // what the contact sends afterwards isn't read
    let reply = bob.sessions.get_mut(&a_id).unwrap().send_text("ok", NOW + 40).unwrap();
    assert!(deliver(&mut alice, &reply, NOW + 40).is_empty());
    assert!(alice.close_chat(&b_id, NOW + 50).is_err(), "an unknown contact was closed");
    // someone else's close ends only their own chat
    let mut carol = inbox(b'C');
    let invite = Invite::from_bytes(&bob.create_invite(B_ADDR).to_bytes().unwrap()).unwrap();
    let init = carol.start_from_invite(&invite, b"utest1carol", "hi").unwrap();
    assert_eq!(deliver(&mut bob, &init, NOW + 60).len(), 1);
    let c_id = carol.me.sig_pub();
    let closing = carol.close_chat(&b_id, NOW + 70).unwrap();
    assert!(matches!(deliver(&mut bob, &closing, NOW + 80).as_slice(), [Event::Closed { peer }] if *peer == c_id));
    assert!(bob.sessions.contains_key(&a_id) && bob.sessions.contains_key(&c_id));
}

#[test]
fn a_malformed_mlkem_key_is_refused() {
    /// The key with its first 12-bit number replaced.
    fn with_first_coefficient(key: &[u8], value: u16) -> Vec<u8> {
        let mut out = key.to_vec();
        out[0] = (value & 0xFF) as u8;
        out[1] = (out[1] & 0xF0) | (value >> 8) as u8;
        out
    }
    let (_, good) = p::mlkem_gen();
    assert!(p::mlkem_encaps(&with_first_coefficient(&good, 3328)).is_ok(), "the largest allowed number was refused");
    for value in [3329u16, 4095] {
        assert!(p::mlkem_encaps(&with_first_coefficient(&good, value)).is_err(), "{value} is not below q = 3329");
    }
    // An invite whose owner signed such a key starts no chat.
    let (mut alice, mut mallory) = (inbox(b'A'), inbox(b'M'));
    let mut invite = Invite::from_bytes(&mallory.create_invite(B_ADDR).to_bytes().unwrap()).unwrap();
    invite.bundle.pqspk = with_first_coefficient(&invite.bundle.pqspk, 4095);
    let mut signed = invite.bundle.pqspk_id.to_be_bytes().to_vec();
    signed.extend_from_slice(&invite.bundle.pqspk);
    invite.bundle.pqspk_sig = p::sign(&mallory.me.sig, p::L_SIG_PQSPK, &signed);
    invite.bundle.verify().unwrap(); // the signature itself is fine
    assert!(alice.start_from_invite(&invite, A_ADDR, "hi").is_err());
    assert!(alice.sessions.is_empty());
}
