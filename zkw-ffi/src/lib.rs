//! Swift-facing API for zkw-core, generated with UniFFI.
//!
//! Swift sees: `ZkwInbox` (one per profile), `ZkwEvent`, `Outgoing`, `VaultUnlock`,
//! and the free functions `vaultCreate`, `vaultUnlock`, `protocolVersion`, `profileKeys`,
//! `recoveryPhrase`, `profileSecretFromPhrase` and `walletSeed`.
//! Byte fields (`Vec<u8>`) arrive in Swift as `Data`.
//!
//! The wallet layer (ZcashLightClientKit) is responsible for actually sending
//! `Outgoing.memos` as one shielded transaction to `Outgoing.toAddress`, and for
//! feeding every received 512-byte memo into `ZkwInbox.receive`.

use std::sync::{Arc, Mutex, MutexGuard};

use bip39::{Language, Mnemonic};
use zeroize::Zeroizing;

use zkw_core::both::{self, Both, Event as AnyEvent, Status};
use zkw_core::session::Event;
use zkw_core::v04::session::{Event as NewEvent, EventKind};
use zkw_core::vault::{self, KdfParams};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum ZkwError {
    #[error("crypto: {0}")]
    Crypto(String),
    #[error("unknown contact")]
    UnknownPeer,
    #[error("invalid input: {0}")]
    InvalidInput(String),
}

impl From<zkw_core::Error> for ZkwError {
    fn from(e: zkw_core::Error) -> Self {
        match e {
            zkw_core::Error::Crypto("unknown contact") => ZkwError::UnknownPeer,
            other => ZkwError::Crypto(other.to_string()),
        }
    }
}

/// Memos to send as ONE shielded transaction (one Orchard output per memo) to `to_address`.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Outgoing {
    pub to_address: Vec<u8>,
    pub memos: Vec<Vec<u8>>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ZkwEvent {
    /// A new contact started a conversation with us (via our invite or accepted request).
    NewSession {
        peer: Vec<u8>,
        text: String,
    },
    Message {
        peer: Vec<u8>,
        text: String,
    },
    Receipt {
        peer: Vec<u8>,
        data: Vec<u8>,
    },
    Reaction {
        peer: Vec<u8>,
        reaction: String,
    },
    Closed {
        peer: Vec<u8>,
    },
    /// Someone sent a cold HELLO. Show in the Requests inbox; never auto-accept.
    Request {
        hello_id: Vec<u8>,
        peer: Vec<u8>,
        address: Vec<u8>,
    },
    /// Reply to our HELLO. Pass `invite` to `complete_hello` to start the chat.
    Bundle {
        peer: Vec<u8>,
        invite: Vec<u8>,
    },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VaultUnlock {
    /// The profile secret for this PIN, or None for a wrong PIN.
    pub secret: Option<Vec<u8>>,
    /// Vault bytes to persist (changed only if a silent wipe ran).
    pub vault: Vec<u8>,
}

/// Whether a chat can be sent in.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ZkwChatStatus {
    Open,
    /// An old chat the user replaced by a newer chat with the same person (`by`: that chat's
    /// contact id). It can be read, and what arrives in it is shown; nothing is sent in it.
    Replaced { by: Vec<u8> },
    /// The contact deleted the chat and said so. A new invite starts a new one.
    EndedByContact,
}

/// What an invite says. Reading it makes no key and changes nothing.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ZkwInviteInfo {
    /// Made by a version before build 8: it cannot start a chat. The person who made it has to
    /// update and make a new one.
    pub older_version: bool,
    /// The inviter's contact id.
    pub inviter: Vec<u8>,
    /// Where the first message goes.
    pub address: Vec<u8>,
    pub invite_id: Vec<u8>,
    /// Unix seconds after which the invite no longer works (none for an older invite).
    pub expiry: Option<u64>,
}

/// Reads an invite. Fails on anything that is not a whole, well-formed invite.
#[uniffi::export]
pub fn invite_info(invite: Vec<u8>) -> Result<ZkwInviteInfo, ZkwError> {
    let i = both::invite_info(&invite)?;
    Ok(ZkwInviteInfo { older_version: i.older_version, inviter: i.inviter, address: i.address, invite_id: i.invite_id.to_vec(), expiry: i.expiry })
}

/// One profile's chats: those made before build 8, which keep the protocol they were made with,
/// and build 8's. A contact id is 32 bytes in an old chat and 67 in a build 8 chat.
#[derive(uniffi::Object)]
pub struct ZkwInbox {
    inner: Mutex<Both>,
}

fn text(b: Vec<u8>) -> String {
    String::from_utf8_lossy(&b).into_owned()
}

fn to_ffi(e: Event) -> ZkwEvent {
    match e {
        Event::NewSession { peer, data } => ZkwEvent::NewSession {
            peer: peer.to_vec(),
            text: text(data),
        },
        Event::Message { peer, data } => ZkwEvent::Message {
            peer: peer.to_vec(),
            text: text(data),
        },
        Event::Receipt { peer, data } => ZkwEvent::Receipt {
            peer: peer.to_vec(),
            data,
        },
        Event::Reaction { peer, data } => ZkwEvent::Reaction {
            peer: peer.to_vec(),
            reaction: text(data),
        },
        Event::Closed { peer } => ZkwEvent::Closed { peer: peer.to_vec() },
        Event::Request(r) => ZkwEvent::Request {
            hello_id: r.hello_id.to_vec(),
            peer: r.ik_sig.to_vec(),
            address: r.address,
        },
        Event::Bundle(inv) => ZkwEvent::Bundle {
            peer: inv.bundle.ik_sig.to_vec(),
            invite: inv.to_bytes().unwrap_or_default(),
        },
    }
}

fn new_to_ffi(e: NewEvent) -> ZkwEvent {
    let NewEvent { kind, peer, data } = e;
    match kind {
        EventKind::NewSession => ZkwEvent::NewSession { peer, text: text(data) },
        EventKind::Message => ZkwEvent::Message { peer, text: text(data) },
        EventKind::Receipt => ZkwEvent::Receipt { peer, data },
        EventKind::Reaction => ZkwEvent::Reaction { peer, reaction: text(data) },
        EventKind::Closed => ZkwEvent::Closed { peer },
    }
}

fn out(o: both::Outgoing) -> Outgoing {
    Outgoing { to_address: o.to_address, memos: o.memos }
}

impl ZkwInbox {
    fn lock(&self) -> Result<MutexGuard<'_, Both>, ZkwError> {
        self.inner
            .lock()
            .map_err(|_| ZkwError::Crypto("state lock poisoned".into()))
    }
}

#[uniffi::export]
impl ZkwInbox {
    /// `seed`: at least 32 bytes derived from the wallet seed. `now`: unix seconds.
    #[uniffi::constructor]
    pub fn new(seed: Vec<u8>, now: u64) -> Result<Arc<Self>, ZkwError> {
        let seed = Zeroizing::new(seed);
        Ok(Arc::new(Self {
            inner: Mutex::new(Both::new(&seed, now)?),
        }))
    }

    /// Our public identity in build 8 chats (P-521 key, 67 bytes). It is the contact id the other
    /// side knows us by, and the inviter id in the invites we make.
    pub fn my_id(&self) -> Result<Vec<u8>, ZkwError> {
        Ok(self.lock()?.my_id()?)
    }

    /// Our public identity in chats made before build 8 (Ed25519 key, 32 bytes).
    pub fn my_old_id(&self) -> Result<Vec<u8>, ZkwError> {
        Ok(self.lock()?.my_old_id())
    }

    /// 60-digit safety number for verifying a contact in person. In a build 8 chat it covers the
    /// whole first exchange of that chat, so it is new with every new chat.
    pub fn safety_number(&self, peer: Vec<u8>) -> Result<String, ZkwError> {
        Ok(self.lock()?.safety_number(&peer)?)
    }

    /// Contact ids we hold a chat with, old chats first.
    pub fn contacts(&self) -> Result<Vec<Vec<u8>>, ZkwError> {
        Ok(self.lock()?.contacts())
    }

    /// Whether this chat was made before build 8.
    pub fn is_old_chat(&self, peer: Vec<u8>) -> Result<bool, ZkwError> {
        Ok(self.lock()?.is_old_chat(&peer)?)
    }

    /// Whether this chat can be sent in. Check before offering the text box.
    pub fn chat_status(&self, peer: Vec<u8>) -> Result<ZkwChatStatus, ZkwError> {
        Ok(match self.lock()?.status(&peer)? {
            Status::Open => ZkwChatStatus::Open,
            Status::Replaced { by } => ZkwChatStatus::Replaced { by },
            Status::EndedByContact => ZkwChatStatus::EndedByContact,
        })
    }

    /// Bytes to show as a QR code / link: always a build 8 invite, good for 7 days from `now`
    /// (unix seconds). `my_address`: a fresh per-contact Unified Address.
    pub fn create_invite(&self, my_address: Vec<u8>, now: u64) -> Result<Vec<u8>, ZkwError> {
        Ok(self.lock()?.create_invite(&my_address, now)?)
    }

    /// We scanned someone's invite. Returns the first message's memos to send. An invite made
    /// before build 8 is refused (see `invite_info`), and so is one that ends within the hour.
    pub fn start_from_invite(
        &self,
        invite: Vec<u8>,
        my_address: Vec<u8>,
        first_text: String,
        now: u64,
    ) -> Result<Outgoing, ZkwError> {
        let (_, o) = self.lock()?.start_from_invite(&invite, &my_address, &first_text, now)?;
        Ok(out(o))
    }

    /// Fails for a chat that is replaced or ended (see `chat_status`); nothing is changed then.
    pub fn send_text(&self, peer: Vec<u8>, text: String, now: u64) -> Result<Outgoing, ZkwError> {
        Ok(out(self.lock()?.send_text(&peer, &text, now)?))
    }

    /// The user says this old chat and this build 8 chat are with the same person. From then on
    /// the old chat is not sent in. It cannot be undone; deleting the old chat removes the mark.
    pub fn link_chats(&self, old_peer: Vec<u8>, new_peer: Vec<u8>) -> Result<(), ZkwError> {
        Ok(self.lock()?.link(&old_peer, &new_peer)?)
    }

    /// "Delete": erases every key and record held for this chat. Sends nothing; later messages
    /// from the contact are dropped unread. False if there is no such contact. Save state after.
    pub fn remove_contact(&self, peer: Vec<u8>) -> Result<bool, ZkwError> {
        Ok(self.lock()?.remove_contact(&peer))
    }

    /// "Delete and tell them": returns one memo to send (one message fee) that tells the contact
    /// the chat has ended, and erases the chat like `remove_contact`. The chat is gone from here
    /// whether or not the memo is sent. Fails for a chat the contact already ended.
    pub fn close_chat(&self, peer: Vec<u8>, now: u64) -> Result<Outgoing, ZkwError> {
        Ok(out(self.lock()?.close_chat(&peer, now)?))
    }

    /// Feed every received 512-byte memo here. Returns an event, or None for
    /// memos that aren't ours, are incomplete chunks, or fail verification.
    pub fn receive(&self, memo: Vec<u8>, now: u64) -> Result<Option<ZkwEvent>, ZkwError> {
        Ok(self.lock()?.receive(&memo, now).map(|e| match e {
            AnyEvent::Old(e) => to_ffi(e),
            AnyEvent::New(e) => new_to_ffi(e),
        }))
    }

    /// Erases what is past its time: ended invites, an unused second chat, old skipped keys.
    /// Call after each sync with the time of the newest block scanned. Save state afterwards.
    pub fn expire(&self, now: u64) -> Result<(), ZkwError> {
        self.lock()?.expire(now);
        Ok(())
    }
}

/// Create the PIN vault. Store the returned bytes; never store the PINs.
/// The panic PIN opens the decoy profile and silently wipes the real one.
#[uniffi::export]
pub fn vault_create(
    real_pin: String,
    real_secret: Vec<u8>,
    duress_pin: String,
    decoy_secret: Vec<u8>,
    panic_pin: String,
) -> Result<Vec<u8>, ZkwError> {
    Ok(vault::create(
        &real_pin,
        &real_secret,
        &duress_pin,
        &decoy_secret,
        &panic_pin,
        KdfParams::default(),
    )?)
}

/// Open the vault with a PIN. Never reveals which profile (real or decoy) opened.
#[uniffi::export]
pub fn vault_unlock(vault: Vec<u8>, pin: String) -> Result<VaultUnlock, ZkwError> {
    let (opened, new_vault) = vault::unlock(&vault, &pin, KdfParams::default())?;
    Ok(VaultUnlock {
        secret: opened.map(|o| o.secret),
        vault: new_vault,
    })
}

#[uniffi::export]
pub fn protocol_version() -> String {
    zkw_core::PROTOCOL.to_string()
}


// ---------------- persistence (save/restore across app restarts) ----------------

/// Keys derived from one profile secret (the wallet seed stored in the duress vault).
#[derive(Debug, Clone, uniffi::Record)]
pub struct ProfileKeys {
    /// Pass to `ZkwInbox(seed:)` / `ZkwInbox.restore`.
    pub identity_seed: Vec<u8>,
    /// Encrypts saved chat state. Keep in memory only; re-derive after unlock.
    pub state_key: Vec<u8>,
}

fn key32(k: &[u8]) -> Result<[u8; 32], ZkwError> {
    k.try_into().map_err(|_| ZkwError::InvalidInput("state key must be 32 bytes".into()))
}

#[uniffi::export]
pub fn profile_keys(profile_secret: Vec<u8>) -> Result<ProfileKeys, ZkwError> {
    let (id, st) = zkw_core::persist::profile_keys(&profile_secret)?;
    Ok(ProfileKeys { identity_seed: id.to_vec(), state_key: st.to_vec() })
}

#[uniffi::export]
impl ZkwInbox {
    /// Restore from `export_sealed` output. Fails on wrong key, tampering, or a different identity.
    /// Reads state saved by builds 1 to 7 as well: its chats carry on, and the next
    /// `export_sealed` writes the newer form, which those builds refuse to open.
    #[uniffi::constructor]
    pub fn restore(identity_seed: Vec<u8>, state_key: Vec<u8>, sealed_state: Vec<u8>) -> Result<Arc<Self>, ZkwError> {
        let seed = Zeroizing::new(identity_seed);
        let clear = Zeroizing::new(zkw_core::persist::open_state(&key32(&state_key)?, &sealed_state)?);
        let json = std::str::from_utf8(&clear).map_err(|_| ZkwError::Crypto("bad saved state".into()))?;
        Ok(Arc::new(Self { inner: Mutex::new(Both::import(&seed, json)?) }))
    }

    /// Encrypted snapshot of all chat state. Save after every send/receive.
    pub fn export_sealed(&self, state_key: Vec<u8>) -> Result<Vec<u8>, ZkwError> {
        let json = Zeroizing::new(self.lock()?.export()?);
        Ok(zkw_core::persist::seal_state(&key32(&state_key)?, json.as_bytes())?)
    }

    /// Call on app launch. Old chats only: keeps the keys that invites made before build 8
    /// depend on in order, until the last of those invites has run out. Save state afterwards
    /// if it returns true.
    pub fn rotate_prekeys_if_due(&self, now: u64) -> Result<bool, ZkwError> {
        Ok(self.lock()?.rotate_prekeys_if_due(now))
    }

    /// The per-contact Zcash address we send to for this contact.
    pub fn contact_address(&self, peer: Vec<u8>) -> Result<Vec<u8>, ZkwError> {
        Ok(self.lock()?.contact_address(&peer)?)
    }
}

// ---------------- recovery phrase (BIP-39) ----------------
//
// Each profile secret is 32 bytes of entropy, which is exactly one 24-word BIP-39 phrase.
// The Zcash wallet uses the standard BIP-39 seed (PBKDF2, empty passphrase), so the same
// phrase also restores the wallet in other Zcash wallets that use 24-word phrases.
// Secrets and seeds are wiped from Rust memory once they have been handed back.

const PROFILE_SECRET_LEN: usize = 32;

fn mnemonic_for(profile_secret: &[u8]) -> Result<Mnemonic, ZkwError> {
    let wrong_length = || ZkwError::InvalidInput("profile secret must be 32 bytes".into());
    if profile_secret.len() != PROFILE_SECRET_LEN {
        return Err(wrong_length());
    }
    Mnemonic::from_entropy_in(Language::English, profile_secret).map_err(|_| wrong_length())
}

/// The profile's 24-word recovery phrase: English BIP-39 words separated by single spaces.
#[uniffi::export]
pub fn recovery_phrase(profile_secret: Vec<u8>) -> Result<String, ZkwError> {
    let secret = Zeroizing::new(profile_secret);
    Ok(mnemonic_for(&secret)?.to_string())
}

/// The profile secret for a 24-word recovery phrase. Case, line breaks and extra spaces are
/// ignored; unknown words, a bad checksum and any length other than 24 words are rejected.
#[uniffi::export]
pub fn profile_secret_from_phrase(phrase: String) -> Result<Vec<u8>, ZkwError> {
    let phrase = Zeroizing::new(phrase);
    let mut normalized = Zeroizing::new(String::with_capacity(phrase.len()));
    for word in phrase.split_whitespace() {
        if !normalized.is_empty() {
            normalized.push(' ');
        }
        normalized.extend(word.chars().flat_map(char::to_lowercase));
    }
    let invalid = || ZkwError::InvalidInput("invalid recovery phrase".into());
    let mnemonic = Mnemonic::parse_in_normalized(Language::English, &normalized).map_err(|_| invalid())?;
    if mnemonic.word_count() != 24 {
        return Err(invalid());
    }
    let (entropy, len) = mnemonic.to_entropy_array();
    let entropy = Zeroizing::new(entropy);
    Ok(entropy[..len].to_vec())
}

/// The 64-byte BIP-39 seed (empty passphrase) for the profile's Zcash wallet.
#[uniffi::export]
pub fn wallet_seed(profile_secret: Vec<u8>) -> Result<Vec<u8>, ZkwError> {
    let secret = Zeroizing::new(profile_secret);
    let seed = Zeroizing::new(mnemonic_for(&secret)?.to_seed_normalized(""));
    Ok(seed.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(bytes: impl AsRef<[u8]>) -> String {
        bytes.as_ref().iter().map(|b| format!("{b:02x}")).collect()
    }

    #[test]
    fn recovery_phrase_matches_bip39_reference_vector() {
        let zero = vec![0u8; 32];
        let phrase = recovery_phrase(zero.clone()).unwrap();
        assert_eq!(phrase, format!("{} art", vec!["abandon"; 23].join(" ")));
        // BIP-39 reference vector (passphrase "TREZOR") checks the seed derivation itself.
        let m = Mnemonic::parse_in_normalized(Language::English, &phrase).unwrap();
        assert_eq!(
            hex(m.to_seed_normalized("TREZOR")),
            "bda85446c68413707090a52022edd26a1c9462295029f2e60cd7c4f2bbd3097170af7a4d73245cafa9c3cca8d561a7c3de6f5d4a10be8ed2a5e608d68f92fcc8"
        );
        // Zignal's wallet seed: same phrase, empty passphrase (cross-checked with Python's PBKDF2).
        assert_eq!(
            hex(wallet_seed(zero).unwrap()),
            "408b285c123836004f4b8842c89324c1f01382450c0d439af345ba7fc49acf705489c6fc77dbd4e3dc1dd8cc6bc9f043db8ada1e243c4a0eafb290d399480840"
        );
    }

    #[test]
    fn recovery_phrase_round_trip_and_normalization() {
        let secret: Vec<u8> = (0..32u8).map(|i| i.wrapping_mul(37).wrapping_add(11)).collect();
        let phrase = recovery_phrase(secret.clone()).unwrap();
        assert_eq!(phrase.split(' ').count(), 24);
        assert_eq!(profile_secret_from_phrase(phrase.clone()).unwrap(), secret);
        let messy = format!("  {}\n", phrase.to_uppercase().replace(' ', "   \n "));
        assert_eq!(profile_secret_from_phrase(messy).unwrap(), secret);
        assert_eq!(wallet_seed(secret.clone()).unwrap().len(), 64);
        assert_ne!(wallet_seed(secret).unwrap(), wallet_seed(vec![0u8; 32]).unwrap());
    }

    #[test]
    fn invalid_recovery_phrases_are_rejected() {
        let phrase = recovery_phrase(vec![7u8; 32]).unwrap();
        let words: Vec<&str> = phrase.split(' ').collect();
        assert!(profile_secret_from_phrase(words[..23].join(" ")).is_err(), "23 words");
        let mut unknown = words.clone();
        unknown[5] = "zignal";
        assert!(profile_secret_from_phrase(unknown.join(" ")).is_err(), "unknown word");
        let mut bad_checksum = words.clone();
        bad_checksum[23] = if words[23] == "abandon" { "ability" } else { "abandon" };
        assert!(profile_secret_from_phrase(bad_checksum.join(" ")).is_err(), "bad checksum");
        let twelve = format!("{} about", vec!["abandon"; 11].join(" "));
        assert!(Mnemonic::parse_in_normalized(Language::English, &twelve).is_ok());
        assert!(profile_secret_from_phrase(twelve).is_err(), "valid 12-word phrase is not a profile");
        assert!(recovery_phrase(vec![0u8; 16]).is_err());
        assert!(wallet_seed(vec![0u8; 31]).is_err());
    }

    const NOW: u64 = 1_790_000_000;

    #[test]
    fn swift_api_restore_after_restart() {
        let keys = profile_keys(vec![9u8; 64]).unwrap();
        let alice = ZkwInbox::new(vec![b'A'; 32], NOW).unwrap();
        let bob = ZkwInbox::new(keys.identity_seed.clone(), NOW).unwrap();
        let invite = bob.create_invite(b"utest1bob".to_vec(), NOW).unwrap();
        let out = alice.start_from_invite(invite, b"utest1alice".to_vec(), "hi".into(), NOW).unwrap();
        for m in out.memos {
            bob.receive(m, NOW).unwrap();
        }
        let sealed = bob.export_sealed(keys.state_key.clone()).unwrap();
        drop(bob);

        assert!(ZkwInbox::restore(keys.identity_seed.clone(), vec![0u8; 32], sealed.clone()).is_err(), "wrong key");
        let bob = ZkwInbox::restore(keys.identity_seed.clone(), keys.state_key.clone(), sealed).unwrap();
        let alice_id = alice.my_id().unwrap();
        assert_eq!(bob.contacts().unwrap(), vec![alice_id.clone()]);
        assert_eq!(bob.contact_address(alice_id.clone()).unwrap(), b"utest1alice");

        let reply = bob.send_text(alice_id, "still here".into(), NOW).unwrap();
        let got: Vec<_> = reply.memos.into_iter().filter_map(|m| alice.receive(m, NOW).unwrap()).collect();
        assert_eq!(got, vec![ZkwEvent::Message { peer: bob.my_id().unwrap(), text: "still here".into() }]);
        assert!(!bob.rotate_prekeys_if_due(NOW).unwrap());
    }

    #[test]
    fn swift_api_end_to_end() {
        let alice = ZkwInbox::new(vec![b'A'; 32], NOW).unwrap();
        let bob = ZkwInbox::new(vec![b'B'; 32], NOW).unwrap();
        let invite = bob.create_invite(b"utest1bob".to_vec(), NOW).unwrap();
        let info = invite_info(invite.clone()).unwrap();
        assert_eq!((info.older_version, info.inviter, info.address, info.expiry), (false, bob.my_id().unwrap(), b"utest1bob".to_vec(), Some(NOW + 7 * 86_400)));
        let out = alice
            .start_from_invite(invite, b"utest1alice".to_vec(), "hi".into(), NOW)
            .unwrap();
        assert_eq!(out.to_address, b"utest1bob");
        assert_eq!(out.memos.len(), 5);
        assert_eq!((alice.my_id().unwrap().len(), alice.my_old_id().unwrap().len()), (67, 32));
        let evs: Vec<_> = out
            .memos
            .into_iter()
            .filter_map(|m| bob.receive(m, NOW).unwrap())
            .collect();
        let alice_id = alice.my_id().unwrap();
        assert_eq!(
            evs,
            vec![ZkwEvent::NewSession {
                peer: alice_id.clone(),
                text: "hi".into()
            }]
        );

        let reply = bob.send_text(alice_id.clone(), "hey".into(), NOW).unwrap();
        assert_eq!(reply.to_address, b"utest1alice");
        let got: Vec<_> = reply
            .memos
            .into_iter()
            .filter_map(|m| alice.receive(m, NOW).unwrap())
            .collect();
        assert_eq!(
            got,
            vec![ZkwEvent::Message {
                peer: bob.my_id().unwrap(),
                text: "hey".into()
            }]
        );

        assert_eq!(
            alice.safety_number(bob.my_id().unwrap()).unwrap(),
            bob.safety_number(alice_id.clone()).unwrap()
        );
        for unknown in [vec![0; 32], vec![2; 67], vec![], vec![0; 40]] {
            assert!(matches!(alice.send_text(unknown.clone(), "x".into(), NOW), Err(ZkwError::UnknownPeer)));
            assert!(matches!(alice.chat_status(unknown.clone()), Err(ZkwError::UnknownPeer)));
            assert!(matches!(alice.contact_address(unknown.clone()), Err(ZkwError::UnknownPeer)));
            assert!(matches!(alice.close_chat(unknown.clone(), NOW), Err(ZkwError::UnknownPeer)));
            assert!(!alice.remove_contact(unknown).unwrap());
        }
        assert_eq!(alice.chat_status(bob.my_id().unwrap()).unwrap(), ZkwChatStatus::Open);
        assert!(!alice.is_old_chat(bob.my_id().unwrap()).unwrap());
        alice.expire(NOW + 3600).unwrap();
        assert_eq!(alice.contacts().unwrap(), vec![bob.my_id().unwrap()]);
    }

    /// Two profiles as builds 1 to 7 left them: a chat on the old protocol, saved as version 1
    /// and sealed, plus an invite that bob made before updating. Returns what the app holds for
    /// each (identity seed, state key, sealed state), and that invite.
    fn saved_by_an_older_build() -> ([(Vec<u8>, Vec<u8>, Vec<u8>); 2], Vec<u8>) {
        use zkw_core::{Identity, Inbox, Invite};
        let (a_seed, b_seed) = (vec![b'A'; 32], vec![b'B'; 32]);
        let mut alice = Inbox::new(Identity::from_seed(&a_seed).unwrap(), NOW);
        let mut bob = Inbox::new(Identity::from_seed(&b_seed).unwrap(), NOW);
        let invite = Invite::from_bytes(&bob.create_invite(b"utest1bob-old").to_bytes().unwrap()).unwrap();
        for memo in alice.start_from_invite(&invite, b"utest1alice-old", "hi from before").unwrap() {
            bob.receive(&memo, NOW);
        }
        let unused = bob.create_invite(b"utest1bob-unused").to_bytes().unwrap();
        let seal = |inbox: &Inbox, key: u8| zkw_core::persist::seal_state(&[key; 32], inbox.export().unwrap().as_bytes()).unwrap();
        ([(a_seed, vec![1; 32], seal(&alice, 1)), (b_seed, vec![2; 32], seal(&bob, 2))], unused)
    }

    fn pass(memos: Vec<Vec<u8>>, to: &ZkwInbox, now: u64) -> Vec<ZkwEvent> {
        memos.into_iter().filter_map(|m| to.receive(m, now).unwrap()).collect()
    }

    #[test]
    fn swift_api_opens_what_an_older_build_saved_and_keeps_its_chats() {
        let ([a, b], unused) = saved_by_an_older_build();
        let alice = ZkwInbox::restore(a.0.clone(), a.1.clone(), a.2.clone()).unwrap();
        let bob = ZkwInbox::restore(b.0.clone(), b.1.clone(), b.2).unwrap();
        let (a_old, b_old) = (alice.my_old_id().unwrap(), bob.my_old_id().unwrap());
        assert_eq!(alice.contacts().unwrap(), vec![b_old.clone()]);
        assert!(alice.is_old_chat(b_old.clone()).unwrap());
        assert_eq!(alice.contact_address(b_old.clone()).unwrap(), b"utest1bob-old");
        assert_eq!(alice.safety_number(b_old.clone()).unwrap(), bob.safety_number(a_old.clone()).unwrap());

        // the old chat carries on, and what is saved now is opened again by this build
        let sent = alice.send_text(b_old.clone(), "after updating".into(), NOW + 60).unwrap();
        assert_eq!(sent.to_address, b"utest1bob-old");
        assert_eq!(pass(sent.memos, &bob, NOW + 60), vec![ZkwEvent::Message { peer: a_old.clone(), text: "after updating".into() }]);
        let resealed = alice.export_sealed(a.1.clone()).unwrap();
        assert_ne!(resealed.len(), a.2.len());
        let alice = ZkwInbox::restore(a.0.clone(), a.1.clone(), resealed).unwrap();
        let sent = bob.send_text(a_old.clone(), "good".into(), NOW + 120).unwrap();
        assert_eq!(pass(sent.memos, &alice, NOW + 120), vec![ZkwEvent::Message { peer: b_old.clone(), text: "good".into() }]);
        assert!(ZkwInbox::restore(b.0, a.1, a.2).is_err(), "another profile's state was opened");

        // an invite made before updating is recognised, and refused when scanned
        let info = invite_info(unused.clone()).unwrap();
        assert_eq!((info.older_version, info.inviter, info.expiry), (true, b_old, None));
        assert!(alice.start_from_invite(unused, b"utest1alice-2".to_vec(), "hi".into(), NOW + 200).is_err());
        assert_eq!(alice.contacts().unwrap().len(), 1);
        assert!(invite_info(b"ZWI2 not an invite".to_vec()).is_err());
    }

    #[test]
    fn swift_api_replacing_and_deleting_chats() {
        let ([a, b], _) = saved_by_an_older_build();
        let alice = ZkwInbox::restore(a.0, a.1.clone(), a.2).unwrap();
        let bob = ZkwInbox::restore(b.0, b.1, b.2).unwrap();
        let (a_old, b_old, a_new, b_new) = (alice.my_old_id().unwrap(), bob.my_old_id().unwrap(), alice.my_id().unwrap(), bob.my_id().unwrap());

        // a build 8 chat beside the old one
        let invite = alice.create_invite(b"utest1alice-new".to_vec(), NOW + 100).unwrap();
        let first = bob.start_from_invite(invite, b"utest1bob-new".to_vec(), "on build 8".into(), NOW + 160).unwrap();
        assert_eq!(pass(first.memos, &alice, NOW + 220), vec![ZkwEvent::NewSession { peer: b_new.clone(), text: "on build 8".into() }]);
        assert_eq!(alice.contacts().unwrap(), vec![b_old.clone(), b_new.clone()]);

        // the user says they are the same person: the old chat is read-only from then on
        assert!(alice.link_chats(b_new.clone(), b_old.clone()).is_err());
        alice.link_chats(b_old.clone(), b_new.clone()).unwrap();
        assert_eq!(alice.chat_status(b_old.clone()).unwrap(), ZkwChatStatus::Replaced { by: b_new.clone() });
        assert!(alice.send_text(b_old.clone(), "wrong chat".into(), NOW + 300).is_err());
        let sent = alice.send_text(b_new.clone(), "right chat".into(), NOW + 300).unwrap();
        assert_eq!(sent.to_address, b"utest1bob-new");
        assert_eq!(pass(sent.memos, &bob, NOW + 300), vec![ZkwEvent::Message { peer: a_new.clone(), text: "right chat".into() }]);
        let alice = ZkwInbox::restore(vec![b'A'; 32], a.1.clone(), alice.export_sealed(a.1).unwrap()).unwrap();
        assert_eq!(alice.chat_status(b_old.clone()).unwrap(), ZkwChatStatus::Replaced { by: b_new.clone() });

        // "Delete and tell them" on the old chat: one memo; bob is told and can only delete
        let closing = alice.close_chat(b_old.clone(), NOW + 400).unwrap();
        assert_eq!((closing.to_address.clone(), closing.memos.len()), (b"utest1bob-old".to_vec(), 1));
        assert_eq!(alice.contacts().unwrap(), vec![b_new.clone()]);
        assert_eq!(pass(closing.memos, &bob, NOW + 400), vec![ZkwEvent::Closed { peer: a_old.clone() }]);
        assert_eq!(bob.chat_status(a_old.clone()).unwrap(), ZkwChatStatus::EndedByContact);
        assert!(bob.send_text(a_old.clone(), "hello?".into(), NOW + 500).is_err());
        assert!(bob.close_chat(a_old.clone(), NOW + 500).is_err());
        assert!(bob.remove_contact(a_old.clone()).unwrap());
        assert!(matches!(bob.chat_status(a_old), Err(ZkwError::UnknownPeer)));

        // "Delete" on the build 8 chat: nothing is sent, and what bob writes next is not read
        assert!(alice.remove_contact(b_new).unwrap());
        assert!(alice.contacts().unwrap().is_empty());
        let sent = bob.send_text(a_new.clone(), "anyone".into(), NOW + 600).unwrap();
        assert!(pass(sent.memos, &alice, NOW + 600).is_empty());
        assert_eq!(bob.chat_status(a_new).unwrap(), ZkwChatStatus::Open);
    }

    #[test]
    fn swift_api_vault() {
        let v = vault_create(
            "2580".into(),
            b"REAL".to_vec(),
            "1111".into(),
            b"DECOY".to_vec(),
            "9753".into(),
        )
        .unwrap();
        assert_eq!(
            vault_unlock(v.clone(), "2580".into()).unwrap().secret,
            Some(b"REAL".to_vec())
        );
        let duress = vault_unlock(v.clone(), "1111".into()).unwrap();
        assert_eq!(duress.secret, Some(b"DECOY".to_vec()));
        assert_eq!(duress.vault, v);
        let panic = vault_unlock(v.clone(), "9753".into()).unwrap();
        assert_eq!(panic.secret, Some(b"DECOY".to_vec()));
        assert_eq!(vault_unlock(panic.vault, "2580".into()).unwrap().secret, None);
        assert_eq!(vault_unlock(v, "0000".into()).unwrap().secret, None);
    }
}
