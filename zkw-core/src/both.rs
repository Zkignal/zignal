//! One inbox for a profile whose chats speak two protocols: the one builds 1 to 7 use (memo
//! version 2) and build 8's (memo version 3).
//!
//! - Chats made before build 8 keep working on the protocol they were made with.
//! - Every new invite is build 8, so every new chat is build 8. An invite made by an older build
//!   is refused: the person who made it has to update and make a new one.
//! - The two protocols cannot read each other, and a person's identity key differs between them
//!   (32 bytes in the old one, 67 in build 8). That length is how each call here finds its side.
//! - A chat that can no longer be sent in is marked here, in the saved state: an old chat the
//!   user replaced by a build 8 chat with the same person, or a chat the contact ended.
//!
//! Saved state is version 2: today's version 1 state as it is, build 8's state beside it, and the
//! marks. Version 1 (written by builds 1 to 7) is read and becomes version 2 at the next save.
//! A build older than 8 refuses version 2, so it never writes over build 8's chats.

use std::collections::BTreeMap;

use serde_json::{json, Value};

use crate::error::{fail, Error, Result};
use crate::identity::{Identity as OldIdentity, Invite as OldInvite, INVITE_MAGIC as OLD_INVITE_MAGIC};
use crate::persist::STATE_VERSION as OLD_STATE_VERSION;
use crate::safety_number as old_safety_number;
use crate::session::{Event as OldEvent, Inbox as OldInbox, K_CLOSE as OLD_K_CLOSE};
use crate::v04::invite::{Identity as NewIdentity, Invite as NewInvite, INVITE_MAGIC as NEW_INVITE_MAGIC};
use crate::v04::primitives::P521_PUB;
use crate::v04::session::{Event as NewEvent, EventKind, Inbox as NewInbox, ENV_VERSION as NEW_MEMO_VERSION};

pub const STATE_VERSION: u64 = 2;
/// Where a memo carries its version (after 0xFF and "ZW").
const MEMO_VERSION_AT: usize = 3;
const OLD_ID: usize = 32;

const UNKNOWN: Error = Error::Crypto("unknown contact");

fn bad() -> Error {
    Error::Crypto("bad saved state")
}

/// Whether a chat can be sent in.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Status {
    Open,
    /// The user started a build 8 chat with the same person and linked the two (old chats only).
    /// It can still be read, and what arrives in it is still shown.
    Replaced { by: Vec<u8> },
    /// The contact deleted the chat on their phone and said so. Nothing sent in it would be read.
    EndedByContact,
}

/// What a memo turned out to be, from whichever protocol read it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Old(OldEvent),
    New(NewEvent),
}

/// Memos to send as one transaction to `to_address`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Outgoing {
    pub to_address: Vec<u8>,
    pub memos: Vec<Vec<u8>>,
}

/// What an invite says, read without making any key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InviteInfo {
    /// Made by a build older than 8: it cannot start a chat here.
    pub older_version: bool,
    /// The inviter's identity key (67 bytes; 32 for an older invite).
    pub inviter: Vec<u8>,
    /// Where the first message goes.
    pub address: Vec<u8>,
    pub invite_id: [u8; 16],
    /// Unix seconds after which the inviter no longer answers. None for an older invite.
    pub expiry: Option<u64>,
}

/// Reads an invite of either kind. Fails on anything that is not a whole, well-formed invite.
pub fn invite_info(invite: &[u8]) -> Result<InviteInfo> {
    if invite.len() >= 4 && &invite[..4] == OLD_INVITE_MAGIC {
        let inv = OldInvite::from_bytes(invite)?;
        return Ok(InviteInfo { older_version: true, inviter: inv.bundle.ik_sig.to_vec(), address: inv.address, invite_id: inv.invite_id, expiry: None });
    }
    if invite.len() >= 4 && &invite[..4] == NEW_INVITE_MAGIC {
        let inv = NewInvite::from_bytes(invite)?;
        return Ok(InviteInfo { older_version: false, inviter: inv.ik.to_vec(), address: inv.address, invite_id: inv.invite_id, expiry: Some(inv.expiry) });
    }
    fail("not an invite")
}

pub struct Both {
    old: OldInbox,
    new: NewInbox,
    /// Chats that can no longer be sent in, by the contact's identity key. Never holds `Open`.
    closed: BTreeMap<Vec<u8>, Status>,
}

fn old_key(peer: &[u8]) -> Option<[u8; OLD_ID]> {
    peer.try_into().ok()
}

impl Both {
    /// A new profile. `seed`: the profile's messaging seed (32 bytes or more); both identities
    /// are made from it, each under its own label. `now`: unix seconds.
    pub fn new(seed: &[u8], now: u64) -> Result<Self> {
        Ok(Self { old: OldInbox::new(OldIdentity::from_seed(seed)?, now), new: NewInbox::new(NewIdentity::from_seed(seed)?, true), closed: BTreeMap::new() })
    }

    /// This profile's identity key in build 8 chats (67 bytes).
    pub fn my_id(&self) -> Result<Vec<u8>> {
        Ok(self.new.my_id()?.to_vec())
    }

    /// This profile's identity key in chats made before build 8 (32 bytes).
    pub fn my_old_id(&self) -> Vec<u8> {
        self.old.me.sig_pub().to_vec()
    }

    /// Every contact a chat is held with, old chats first.
    pub fn contacts(&self) -> Vec<Vec<u8>> {
        let mut old: Vec<Vec<u8>> = self.old.sessions.keys().map(|k| k.to_vec()).collect();
        old.sort();
        old.extend(self.new.contacts());
        old
    }

    fn known(&self, peer: &[u8]) -> bool {
        match old_key(peer) {
            Some(k) => self.old.sessions.contains_key(&k),
            None => self.new.sessions_with(peer) > 0,
        }
    }

    /// Whether the chat with this contact is from before build 8.
    pub fn is_old_chat(&self, peer: &[u8]) -> Result<bool> {
        if !self.known(peer) {
            return Err(UNKNOWN);
        }
        Ok(peer.len() == OLD_ID)
    }

    pub fn status(&self, peer: &[u8]) -> Result<Status> {
        if !self.known(peer) {
            return Err(UNKNOWN);
        }
        Ok(self.closed.get(peer).cloned().unwrap_or(Status::Open))
    }

    /// 60 digits to compare in person. In a build 8 chat they cover the whole first exchange of
    /// that chat; in an old chat, the two identity keys.
    pub fn safety_number(&self, peer: &[u8]) -> Result<String> {
        match old_key(peer) {
            Some(k) if self.old.sessions.contains_key(&k) => Ok(old_safety_number(&self.old.me.sig_pub(), &k)),
            Some(_) => Err(UNKNOWN),
            None => Ok(self.new.active(peer)?.safety_number()),
        }
    }

    /// The address messages to this contact go to.
    pub fn contact_address(&self, peer: &[u8]) -> Result<Vec<u8>> {
        match old_key(peer) {
            Some(k) => Ok(self.old.sessions.get(&k).ok_or(UNKNOWN)?.peer_addr.clone()),
            None => Ok(self.new.active(peer)?.peer_address().to_vec()),
        }
    }

    /// A new invite (always build 8), good for 7 days. `my_addr`: a fresh address for this contact.
    pub fn create_invite(&mut self, my_addr: &[u8], now: u64) -> Result<Vec<u8>> {
        self.new.create_invite(my_addr, now)
    }

    /// Starts a chat from a scanned invite. Returns the contact's identity key and the first
    /// message. An invite made by a build older than 8 is refused.
    pub fn start_from_invite(&mut self, invite: &[u8], my_addr: &[u8], first_text: &str, now: u64) -> Result<(Vec<u8>, Outgoing)> {
        let info = invite_info(invite)?;
        if info.older_version {
            return fail("this invite was made by an older version; ask your contact to update and send a new one");
        }
        let (peer, memos) = self.new.start_from_invite(invite, my_addr, first_text.as_bytes(), now)?;
        // A new chat with someone who had ended the last one: it is open again.
        self.closed.remove(&peer);
        Ok((peer, Outgoing { to_address: info.address, memos }))
    }

    pub fn send_text(&mut self, peer: &[u8], text: &str, now: u64) -> Result<Outgoing> {
        match self.status(peer)? {
            Status::Open => {}
            Status::Replaced { .. } => return fail("this chat was replaced by a new one; send in the new chat"),
            Status::EndedByContact => return fail("the contact ended this chat; a new invite starts a new one"),
        }
        let to_address = self.contact_address(peer)?;
        let memos = match old_key(peer) {
            Some(k) => self.old.sessions.get_mut(&k).ok_or(UNKNOWN)?.send_text(text, now)?,
            None => self.new.send_text(peer, text.as_bytes(), now)?,
        };
        Ok(Outgoing { to_address, memos })
    }

    /// Marks an old chat as replaced by a build 8 chat with the same person. The user says the
    /// two are the same person; nothing in the keys can show it. From then on the old chat is
    /// not sent in. It cannot be undone; deleting the old chat removes the mark with it.
    pub fn link(&mut self, old_peer: &[u8], new_peer: &[u8]) -> Result<()> {
        if old_peer.len() != OLD_ID || new_peer.len() != P521_PUB {
            return fail("a link goes from an old chat to a new one");
        }
        if !self.known(old_peer) || !self.known(new_peer) {
            return Err(UNKNOWN);
        }
        self.closed.insert(old_peer.to_vec(), Status::Replaced { by: new_peer.to_vec() });
        Ok(())
    }

    /// "Delete": erases every key and record held for this contact's chat. Sends nothing.
    /// Returns false if there is no such contact.
    pub fn remove_contact(&mut self, peer: &[u8]) -> bool {
        self.closed.remove(peer);
        match old_key(peer) {
            Some(k) => self.old.remove_contact(&k),
            None => self.new.remove_contact(peer),
        }
    }

    /// "Delete and tell them": one message saying the chat has ended, then the same erasing.
    /// Refused for a chat the contact already ended (nobody is left to read it).
    pub fn close_chat(&mut self, peer: &[u8], now: u64) -> Result<Outgoing> {
        if self.status(peer)? == Status::EndedByContact {
            return fail("the contact already ended this chat");
        }
        let to_address = self.contact_address(peer)?;
        let memos = match old_key(peer) {
            Some(k) => self.old.close_chat(&k, now)?,
            None => self.new.close_chat(peer, now)?,
        };
        self.closed.remove(peer);
        Ok(Outgoing { to_address, memos })
    }

    /// Feed every 512-byte memo the wallet finds here. Returns what it turned out to be, or None
    /// for anything that is not for this profile, not whole yet, a repeat or damaged.
    pub fn receive(&mut self, memo: &[u8], now: u64) -> Option<Event> {
        match *memo.get(MEMO_VERSION_AT)? {
            crate::envelope::VERSION => {
                let event = self.old.receive(memo, now)?;
                if let OldEvent::Closed { peer } = &event {
                    self.closed.insert(peer.to_vec(), Status::EndedByContact);
                }
                Some(Event::Old(event))
            }
            NEW_MEMO_VERSION => {
                let event = self.new.receive(memo, now)?;
                match event.kind {
                    EventKind::Closed => {
                        self.closed.insert(event.peer.clone(), Status::EndedByContact);
                    }
                    // They used a new invite of ours after ending the last chat: open again.
                    EventKind::NewSession => {
                        self.closed.remove(&event.peer);
                    }
                    _ => {}
                }
                Some(Event::New(event))
            }
            _ => None,
        }
    }

    /// Erases what is past its time. Run on every sync with the time of the chain's last block.
    pub fn expire(&mut self, now: u64) {
        self.new.expire(now);
    }

    /// Old chats only: keeps the keys that invites made before build 8 depend on in order.
    pub fn rotate_prekeys_if_due(&mut self, now: u64) -> bool {
        self.old.rotate_prekeys_if_due(now)
    }

    // ---------- saved state ----------
    /// Everything needed to carry on later. Holds secret keys: store it sealed, never in clear.
    pub fn export(&self) -> Result<String> {
        let old: Value = serde_json::from_str(&self.old.export()?).map_err(|_| bad())?;
        let closed: Vec<Value> = self
            .closed
            .iter()
            .map(|(peer, status)| match status {
                Status::Replaced { by } => json!([hex::encode(peer), "replaced", hex::encode(by)]),
                _ => json!([hex::encode(peer), "ended"]),
            })
            .collect();
        Ok(json!({ "v": STATE_VERSION, "old": old, "new": self.new.export_value()?, "closed": closed }).to_string())
    }

    /// Rebuilds a profile from saved state: version 2 (this code), or version 1 as written by
    /// builds 1 to 7, which has no build 8 chats yet. Fails if the state belongs to another seed.
    pub fn import(seed: &[u8], state: &str) -> Result<Self> {
        let (old_identity, new_identity) = (OldIdentity::from_seed(seed)?, NewIdentity::from_seed(seed)?);
        let v: Value = serde_json::from_str(state).map_err(|_| bad())?;
        match v["v"].as_u64() {
            Some(OLD_STATE_VERSION) => Ok(Self { old: OldInbox::import(old_identity, state)?, new: NewInbox::new(new_identity, true), closed: BTreeMap::new() }),
            Some(STATE_VERSION) => {
                let mut both = Self {
                    old: OldInbox::import(old_identity, &v["old"].to_string())?,
                    new: NewInbox::import_value(new_identity, &v["new"])?,
                    closed: BTreeMap::new(),
                };
                for entry in v["closed"].as_array().ok_or_else(bad)? {
                    let peer = hex::decode(entry[0].as_str().ok_or_else(bad)?).map_err(|_| bad())?;
                    let status = match (entry[1].as_str(), &entry[2]) {
                        (Some("ended"), Value::Null) => Status::EndedByContact,
                        (Some("replaced"), Value::String(by)) => {
                            let by = hex::decode(by).map_err(|_| bad())?;
                            if peer.len() != OLD_ID || by.len() != P521_PUB {
                                return Err(bad());
                            }
                            Status::Replaced { by }
                        }
                        _ => return Err(bad()),
                    };
                    // A mark is only kept for a chat that is held.
                    if !both.known(&peer) || both.closed.insert(peer, status).is_some() {
                        return Err(bad());
                    }
                }
                Ok(both)
            }
            _ => fail("unsupported saved state version"),
        }
    }
}

// The old protocol's close notice is the same kind number as build 8's; the app shows both alike.
const _: () = assert!(OLD_K_CLOSE == crate::v04::session::K_CLOSE);
