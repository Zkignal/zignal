//! Memos, sessions, the first message and the inbox of the build 8 protocol.
//!
//! A port of the Python model's `Envelope`, `Reassembler`, `Session`, `initiate`, `respond` and
//! `Inbox`. The cross-play test (examples/v04_inbox_harness.rs) runs this code against the model.

use std::collections::BTreeMap;

use serde_json::{json, Value};
use zeroize::Zeroizing;

use super::invite::{
    self as inv, Identity, Invite, InviteRecord, ADDR_FIELD, DAY, ID_PT_LEN, INIT_HEAD, INVITE_ID_LEN, INVITE_LIFE_S,
    INVITE_SEND_MARGIN_S, SECRET_LEN,
};
use super::primitives as p;
use super::primitives::P521_PUB;
use super::ratchet::{Ratchet, ENC_HEADER_LEN, TAG};
use super::store::{arr, bad, flag, h, hx, list, num};
use crate::envelope::{HEADER_LEN, MAX_BODY, MAX_CHUNKS, MEMO_LEN};
use crate::error::{fail, Error, Result};
use crate::primitives::{aead_open, aead_seal, rand_array, rand_vec};

/// Build 8 memos carry version 3. Today's carry 2, so each protocol ignores the other's memos.
pub const ENV_VERSION: u8 = 3;
pub const T_INIT: u8 = 0x03;
pub const T_MSG: u8 = 0x10;
pub const K_TEXT: u8 = 0x01;
pub const K_RECEIPT: u8 = 0x02;
pub const K_REACTION: u8 = 0x03;
pub const K_CLOSE: u8 = 0x7F;

/// A second chat with the same contact, unused this long, is erased.
pub const SPARE_SESSION_TTL_S: u64 = 7 * DAY;
pub const SEEN_TTL_S: u64 = 30 * DAY;
pub const MAX_SESSIONS_PER_CONTACT: usize = 2;
/// Far above any real count of chats started and messages read (2^53).
const MAX_TICK: u64 = 1 << 53;
pub const EPOCH_S: u64 = DAY;
const REASM_TTL_S: u64 = 3600;
const REASM_MAX_PENDING: usize = 64;
/// Bytes in front of the first ratchet message inside a first message.
const INIT_PREFIX: usize = INIT_HEAD + ID_PT_LEN + TAG;

// ---------- memos ----------
struct Envelope {
    kind: u8,
    conv_tag: [u8; 8],
    index: u8,
    total: u8,
    msg_id: [u8; 8],
    body: Vec<u8>,
}

impl Envelope {
    fn encode(&self) -> Result<Vec<u8>> {
        if self.body.len() > MAX_BODY {
            return fail("memo body too long");
        }
        let mut out = Vec::with_capacity(MEMO_LEN);
        out.extend_from_slice(&[0xFF, b'Z', b'W', ENV_VERSION, self.kind]);
        out.extend_from_slice(&self.conv_tag);
        out.extend_from_slice(&[self.index, self.total]);
        out.extend_from_slice(&self.msg_id);
        out.extend_from_slice(&(self.body.len() as u16).to_be_bytes());
        out.extend_from_slice(&self.body);
        out.extend_from_slice(&rand_vec(MEMO_LEN - HEADER_LEN - self.body.len()));
        Ok(out)
    }

    fn decode(memo: &[u8]) -> Option<Self> {
        if memo.len() != MEMO_LEN || memo[..3] != [0xFF, b'Z', b'W'] || memo[3] != ENV_VERSION {
            return None;
        }
        let (kind, index, total) = (memo[4], memo[13], memo[14]);
        let body_len = usize::from(u16::from_be_bytes([memo[23], memo[24]]));
        if (kind != T_INIT && kind != T_MSG) || body_len > MAX_BODY || total == 0 || usize::from(total) > MAX_CHUNKS || index >= total {
            return None;
        }
        let mut conv_tag = [0u8; 8];
        conv_tag.copy_from_slice(&memo[5..13]);
        let mut msg_id = [0u8; 8];
        msg_id.copy_from_slice(&memo[15..23]);
        Some(Self { kind, conv_tag, index, total, msg_id, body: memo[HEADER_LEN..HEADER_LEN + body_len].to_vec() })
    }
}

fn memos_needed(payload_len: usize) -> usize {
    payload_len.div_ceil(MAX_BODY).max(1)
}

/// Cuts a payload into 512-byte memos. More than 15 memos is refused.
pub fn split(kind: u8, conv_tag: [u8; 8], payload: &[u8]) -> Result<Vec<Vec<u8>>> {
    let total = memos_needed(payload.len());
    if total > MAX_CHUNKS {
        return fail("payload needs too many memos");
    }
    let msg_id = rand_array::<8>();
    let mut out = Vec::with_capacity(total);
    for index in 0..total {
        let start = index * MAX_BODY;
        let end = payload.len().min(start + MAX_BODY);
        let body = payload[start.min(payload.len())..end].to_vec();
        out.push(Envelope { kind, conv_tag, index: index as u8, total: total as u8, msg_id, body }.encode()?);
    }
    Ok(out)
}

struct Pending {
    msg_id: [u8; 8],
    first_seen: u64,
    kind: u8,
    total: u8,
    conv_tag: [u8; 8],
    parts: BTreeMap<u8, Vec<u8>>,
}

/// Puts a message's memos back together. Holds at most 64 unfinished messages, each for an hour.
struct Reassembler {
    pending: Vec<Pending>,
}

type Whole = (u8, [u8; 8], [u8; 8], Vec<u8>); // type, conversation tag, message id, payload

impl Reassembler {
    fn new() -> Self {
        Self { pending: Vec::new() }
    }

    fn add(&mut self, env: Envelope, now: u64) -> Option<Whole> {
        self.pending.retain(|e| now.saturating_sub(e.first_seen) <= REASM_TTL_S);
        if env.total == 1 {
            return Some((env.kind, env.conv_tag, env.msg_id, env.body));
        }
        let at = match self.pending.iter().position(|e| e.msg_id == env.msg_id) {
            Some(i) => i,
            None => {
                if self.pending.len() >= REASM_MAX_PENDING {
                    let oldest = self.pending.iter().enumerate().min_by_key(|(_, e)| e.first_seen).map(|(i, _)| i)?;
                    self.pending.remove(oldest);
                }
                self.pending.push(Pending {
                    msg_id: env.msg_id,
                    first_seen: now,
                    kind: env.kind,
                    total: env.total,
                    conv_tag: env.conv_tag,
                    parts: BTreeMap::new(),
                });
                self.pending.len() - 1
            }
        };
        let entry = &mut self.pending[at];
        if (entry.kind, entry.total, entry.conv_tag) != (env.kind, env.total, env.conv_tag) {
            return None;
        }
        entry.parts.insert(env.index, env.body);
        if entry.parts.len() == usize::from(entry.total) {
            let done = self.pending.remove(at);
            let payload: Vec<u8> = done.parts.into_values().flatten().collect();
            return Some((done.kind, done.conv_tag, done.msg_id, payload));
        }
        None
    }
}

// ---------- one chat ----------
#[derive(Clone)]
pub struct Session {
    peer_ik: [u8; P521_PUB],
    peer_addr: Vec<u8>,
    my_addr: Vec<u8>,
    ad: Vec<u8>,
    conv_key: Zeroizing<[u8; 32]>,
    th: [u8; 64],
    ratchet: Ratchet,
    i_started: bool,
    /// Order of "I started it" or "I last received on it".
    activity: u64,
    last_recv: u64,
    seen: BTreeMap<[u8; 8], u64>,
}

fn epoch(now: u64) -> Result<u32> {
    u32::try_from(now / EPOCH_S).map_err(|_| Error::Crypto("time out of range"))
}

impl Session {
    pub fn peer_id(&self) -> &[u8; P521_PUB] {
        &self.peer_ik
    }
    pub fn peer_address(&self) -> &[u8] {
        &self.peer_addr
    }
    pub fn my_address(&self) -> &[u8] {
        &self.my_addr
    }
    pub fn i_started(&self) -> bool {
        self.i_started
    }
    /// 60 digits over this chat's whole handshake.
    pub fn safety_number(&self) -> String {
        inv::safety_number(&self.th)
    }
    /// Secrets mixed in so far by the post-quantum renewal.
    pub fn mixes(&self) -> u32 {
        self.ratchet.mixes()
    }

    fn to_value(&self) -> Value {
        json!({
            "peer_ik": h(&self.peer_ik), "peer_addr": h(&self.peer_addr), "my_addr": h(&self.my_addr),
            "ad": h(&self.ad), "conv_key": h(&self.conv_key[..]), "th": h(&self.th),
            "ratchet": self.ratchet.to_value(),
            "i_started": self.i_started, "activity": self.activity, "last_recv": self.last_recv,
            "seen": self.seen.iter().map(|(id, t)| json!([h(id), t])).collect::<Vec<_>>(),
        })
    }

    fn from_value(v: &Value, my_id: &[u8; P521_PUB]) -> Result<Self> {
        let peer_ik = arr::<P521_PUB>(&v["peer_ik"])?;
        p::p521_check(&peer_ik).map_err(|_| bad())?;
        let (peer_addr, my_addr) = (hx(&v["peer_addr"])?, hx(&v["my_addr"])?);
        if peer_addr.is_empty() || peer_addr.len() > ADDR_FIELD || my_addr.is_empty() || my_addr.len() > ADDR_FIELD {
            return Err(bad());
        }
        let mut seen = BTreeMap::new();
        for e in list(&v["seen"])? {
            seen.insert(arr::<8>(&e[0])?, num(&e[1])?);
        }
        // What every message of this chat is bound to is made from the fields beside it; a state
        // in which they disagree is not one this code wrote.
        let (th, i_started) = (arr::<64>(&v["th"])?, flag(&v["i_started"])?);
        let ad = if i_started {
            inv::ad(&th, my_id, &peer_ik, &my_addr, &peer_addr)
        } else {
            inv::ad(&th, &peer_ik, my_id, &peer_addr, &my_addr)
        }
        .map_err(|_| bad())?;
        if hx(&v["ad"])? != ad {
            return Err(bad());
        }
        Ok(Self {
            peer_ik,
            peer_addr,
            my_addr,
            ad,
            conv_key: Zeroizing::new(arr::<32>(&v["conv_key"])?),
            th,
            ratchet: Ratchet::from_value(&v["ratchet"])?,
            i_started,
            activity: num(&v["activity"])?,
            last_recv: num(&v["last_recv"])?,
            seen,
        })
    }

    fn tags(&self, now: u64) -> Vec<[u8; 8]> {
        let e = now / EPOCH_S;
        [e.checked_sub(1), Some(e), e.checked_add(1)]
            .into_iter()
            .flatten()
            .filter_map(|x| u32::try_from(x).ok())
            .map(|x| inv::conv_tag(&self.conv_key[..], x))
            .collect()
    }

    fn send(&mut self, kind: u8, data: &[u8], now: u64) -> Result<Vec<Vec<u8>>> {
        let tag = inv::conv_tag(&self.conv_key[..], epoch(now)?);
        // Refuse before the ratchet moves: key pieces only fill the last memo, so the count is known.
        if memos_needed(ENC_HEADER_LEN + TAG + 2 + data.len()) > MAX_CHUNKS {
            return fail("payload needs too many memos");
        }
        let wire = self.ratchet.encrypt(kind, data, &self.ad, 0)?;
        split(T_MSG, tag, &wire)
    }
}

/// Starts a chat from an invite. Returns the session and the first message's memos.
pub fn initiate(me: &Identity, my_addr: &[u8], invite_bytes: &[u8], first_text: &[u8], now: u64, pq: bool) -> Result<(Session, Vec<Vec<u8>>)> {
    initiate_as(me, my_addr, invite_bytes, K_TEXT, first_text, now, pq)
}

/// `initiate` with the first message's kind given. A chat always starts with a text; the tests
/// use other kinds to show that the other side refuses them.
fn initiate_as(me: &Identity, my_addr: &[u8], invite_bytes: &[u8], first_kind: u8, first_text: &[u8], now: u64, pq: bool) -> Result<(Session, Vec<Vec<u8>>)> {
    let invite = Invite::from_bytes(invite_bytes)?;
    if now.saturating_add(INVITE_SEND_MARGIN_S) > invite.expiry {
        return fail("invite has ended or ends within the hour");
    }
    let my_pub = me.public()?;
    if invite.ik == my_pub {
        return fail("own invite");
    }
    if my_addr.is_empty() || my_addr.len() > ADDR_FIELD {
        return fail("bad address length");
    }
    if memos_needed(INIT_PREFIX + ENC_HEADER_LEN + TAG + 2 + first_text.len()) > MAX_CHUNKS {
        return fail("payload needs too many memos");
    }
    let ek = p::p521_gen();
    let ek_pub = p::p521_pub(&ek[..])?;
    let dh1 = p::dh(me.private(), &invite.otk)?;
    let dh2 = p::dh(&ek[..], &invite.ik)?;
    let dh3 = p::dh(&ek[..], &invite.otk)?;
    let (ct, ss) = p::kem_encaps(&invite.pq_ek)?;
    let mut head = Vec::with_capacity(INIT_HEAD);
    head.extend_from_slice(&invite.invite_id);
    head.extend_from_slice(&ek_pub);
    head.extend_from_slice(&ct);
    let (id_key, id_nonce) = inv::id_key(&dh3[..], &ss[..], &invite.secret, &inv::th0(invite_bytes, &head)?)?;
    let mut id_pt = Vec::with_capacity(ID_PT_LEN);
    id_pt.extend_from_slice(&my_pub);
    id_pt.extend_from_slice(&(my_addr.len() as u16).to_be_bytes());
    id_pt.extend_from_slice(my_addr);
    id_pt.resize(ID_PT_LEN, 0);
    let enc_id = aead_seal(&id_key[..], &id_nonce, &id_pt, &head)?;
    let th = inv::th(invite_bytes, &head, &enc_id)?;
    let keys = inv::handshake_kdf(&dh1[..], &dh2[..], &dh3[..], &ss[..], &invite.secret, &th)?;
    let ad = inv::ad(&th, &my_pub, &invite.ik, my_addr, &invite.address)?;
    let mut ratchet = Ratchet::init_initiator(&keys.sk, &invite.otk, &keys.hka, &keys.nhkb, pq)?;
    let first = ratchet.encrypt(first_kind, first_text, &ad, INIT_PREFIX)?;
    let mut payload = head;
    payload.extend_from_slice(&enc_id);
    payload.extend_from_slice(&first);
    let memos = split(T_INIT, rand_array::<8>(), &payload)?;
    let session = Session {
        peer_ik: invite.ik,
        peer_addr: invite.address,
        my_addr: my_addr.to_vec(),
        ad,
        conv_key: keys.conv_key,
        th,
        ratchet,
        i_started: true,
        activity: 0,
        last_recv: 0,
        seen: BTreeMap::new(),
    };
    Ok((session, memos))
}

/// Opens a first message with the invite's kept secrets. `now` is the chain time of the block
/// that mined it. Returns the session, and the kind and data of the message inside.
pub fn respond(me: &Identity, rec: &InviteRecord, payload: &[u8], now: u64, pq: bool) -> Result<(Session, u8, Vec<u8>)> {
    if now > rec.expiry {
        return fail("invite has ended");
    }
    if payload.len() < INIT_PREFIX + ENC_HEADER_LEN + TAG + 2 {
        return fail("first message too short");
    }
    let head = &payload[..INIT_HEAD];
    let ek_pub = &head[INVITE_ID_LEN..INVITE_ID_LEN + P521_PUB];
    let ct = &head[INVITE_ID_LEN + P521_PUB..];
    let enc_id = &payload[INIT_HEAD..INIT_PREFIX];
    let first = &payload[INIT_PREFIX..];
    let my_pub = me.public()?;
    let dh3 = p::dh(&rec.otk_priv[..], ek_pub)?;
    let ss = p::kem_decaps(&rec.pq_seed[..], ct)?;
    let (id_key, id_nonce) = inv::id_key(&dh3[..], &ss[..], &rec.secret[..], &inv::th0(&rec.invite_bytes, head)?)?;
    let id_pt = aead_open(&id_key[..], &id_nonce, enc_id, head)?;
    if id_pt.len() != ID_PT_LEN {
        return fail("bad identity block");
    }
    let mut peer_ik = [0u8; P521_PUB];
    peer_ik.copy_from_slice(&id_pt[..P521_PUB]);
    let alen = usize::from(u16::from_be_bytes([id_pt[P521_PUB], id_pt[P521_PUB + 1]]));
    if alen == 0 || alen > ADDR_FIELD {
        return fail("bad address length");
    }
    let peer_addr = id_pt[P521_PUB + 2..P521_PUB + 2 + alen].to_vec();
    if peer_ik == my_pub {
        return fail("own identity");
    }
    let dh1 = p::dh(&rec.otk_priv[..], &peer_ik)?;
    let dh2 = p::dh(me.private(), ek_pub)?;
    let th = inv::th(&rec.invite_bytes, head, enc_id)?;
    let keys = inv::handshake_kdf(&dh1[..], &dh2[..], &dh3[..], &ss[..], &rec.secret[..], &th)?;
    let ad = inv::ad(&th, &peer_ik, &my_pub, &peer_addr, &rec.my_addr)?;
    let mut ratchet = Ratchet::init_responder(&keys.sk, &rec.otk_priv[..], &keys.hka, &keys.nhkb, pq)?;
    let (kind, data) = ratchet.decrypt(first, &ad, now)?;
    let session = Session {
        peer_ik,
        peer_addr,
        my_addr: rec.my_addr.clone(),
        ad,
        conv_key: keys.conv_key,
        th,
        ratchet,
        i_started: false,
        activity: 0,
        last_recv: 0,
        seen: BTreeMap::new(),
    };
    Ok((session, kind, data))
}

// ---------- one profile ----------
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EventKind {
    NewSession,
    Message,
    Receipt,
    Reaction,
    /// The contact deleted the chat and said so.
    Closed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Event {
    pub kind: EventKind,
    pub peer: Vec<u8>,
    pub data: Vec<u8>,
}

/// One profile: identity, open invites, chats. Feed it every 512-byte memo with the chain time.
pub struct Inbox {
    me: Identity,
    pq: bool,
    invites: BTreeMap<[u8; INVITE_ID_LEN], InviteRecord>,
    sessions: BTreeMap<Vec<u8>, Vec<Session>>,
    reasm: Reassembler,
    tick: u64,
}

impl Inbox {
    pub fn new(identity: Identity, pq: bool) -> Self {
        Self { me: identity, pq, invites: BTreeMap::new(), sessions: BTreeMap::new(), reasm: Reassembler::new(), tick: 0 }
    }

    pub fn my_id(&self) -> Result<[u8; P521_PUB]> {
        self.me.public()
    }

    pub fn contacts(&self) -> Vec<Vec<u8>> {
        self.sessions.keys().cloned().collect()
    }

    pub fn open_invites(&self) -> usize {
        self.invites.len()
    }

    /// How many chats are held with this contact (two at most).
    pub fn sessions_with(&self, peer: &[u8]) -> usize {
        self.sessions.get(peer).map_or(0, |l| l.len())
    }

    /// The chat that is used for sending: the one started or received on last.
    pub fn active(&self, peer: &[u8]) -> Result<&Session> {
        self.sessions.get(peer).and_then(|l| l.iter().max_by_key(|s| s.activity)).ok_or(Error::Crypto("unknown contact"))
    }

    fn active_mut(&mut self, peer: &[u8]) -> Result<&mut Session> {
        self.sessions.get_mut(peer).and_then(|l| l.iter_mut().max_by_key(|s| s.activity)).ok_or(Error::Crypto("unknown contact"))
    }

    fn add(&mut self, mut session: Session, now: u64) {
        self.tick = self.tick.saturating_add(1);
        session.activity = self.tick;
        session.last_recv = now;
        let list = self.sessions.entry(session.peer_ik.to_vec()).or_default();
        list.push(session);
        while list.len() > MAX_SESSIONS_PER_CONTACT {
            if let Some(oldest) = list.iter().enumerate().min_by_key(|(_, s)| s.activity).map(|(i, _)| i) {
                list.remove(oldest);
            }
        }
    }

    /// A new invite, good for 7 days. Its secret halves are kept only until it is used or ends.
    pub fn create_invite(&mut self, my_addr: &[u8], now: u64) -> Result<Vec<u8>> {
        let otk = p::p521_gen();
        let (pq_seed, pq_ek) = p::kem_gen()?;
        let invite = Invite {
            address: my_addr.to_vec(),
            ik: self.me.public()?,
            otk: p::p521_pub(&otk[..])?,
            pq_ek,
            secret: rand_array::<SECRET_LEN>(),
            expiry: now.checked_add(INVITE_LIFE_S).ok_or(Error::Crypto("time out of range"))?,
            invite_id: rand_array::<INVITE_ID_LEN>(),
        };
        let bytes = invite.to_bytes()?;
        self.invites.insert(
            invite.invite_id,
            InviteRecord {
                invite_bytes: bytes.clone(),
                my_addr: my_addr.to_vec(),
                otk_priv: otk,
                pq_seed,
                secret: Zeroizing::new(invite.secret),
                expiry: invite.expiry,
            },
        );
        Ok(bytes)
    }

    /// Returns the contact's id and the first message's memos.
    pub fn start_from_invite(&mut self, invite_bytes: &[u8], my_addr: &[u8], text: &[u8], now: u64) -> Result<(Vec<u8>, Vec<Vec<u8>>)> {
        let (session, memos) = initiate(&self.me, my_addr, invite_bytes, text, now, self.pq)?;
        let peer = session.peer_ik.to_vec();
        self.add(session, now);
        Ok((peer, memos))
    }

    pub fn send_text(&mut self, peer: &[u8], text: &[u8], now: u64) -> Result<Vec<Vec<u8>>> {
        self.active_mut(peer)?.send(K_TEXT, text, now)
    }

    /// Erases every chat with this contact: keys, state, everything held here. Sends nothing.
    /// Later messages from them are dropped unread.
    pub fn remove_contact(&mut self, peer: &[u8]) -> bool {
        self.sessions.remove(peer).is_some()
    }

    /// "Delete and tell them": one message that says the chat is closed, then the same erasing.
    pub fn close_chat(&mut self, peer: &[u8], now: u64) -> Result<Vec<Vec<u8>>> {
        let memos = self.active_mut(peer)?.send(K_CLOSE, &[], now)?;
        self.sessions.remove(peer);
        Ok(memos)
    }

    /// Erases what is past its time: ended invites, an unused second chat, old skipped keys.
    /// Run with the chain time already scanned, on every sync.
    pub fn expire(&mut self, now: u64) {
        self.invites.retain(|_, r| now <= r.expiry);
        for list in self.sessions.values_mut() {
            let Some(active) = list.iter().map(|s| s.activity).max() else { continue };
            list.retain(|s| s.activity == active || now.saturating_sub(s.last_recv) <= SPARE_SESSION_TTL_S);
            for s in list.iter_mut() {
                s.seen.retain(|_, seen| now.saturating_sub(*seen) < SEEN_TTL_S);
                s.ratchet.purge(now);
            }
        }
    }

    /// Returns what a memo turned out to be, or None for anything that is not for this profile,
    /// not whole yet, a repeat, damaged or past its time.
    pub fn receive(&mut self, memo: &[u8], now: u64) -> Option<Event> {
        let env = Envelope::decode(memo)?;
        let (kind, tag, msg_id, payload) = self.reasm.add(env, now)?;
        self.expire(now);
        if kind == T_INIT {
            let id: [u8; INVITE_ID_LEN] = payload.get(..INVITE_ID_LEN)?.try_into().ok()?;
            let rec = self.invites.get(&id)?;
            let (session, first_kind, data) = respond(&self.me, rec, &payload, now, self.pq).ok()?;
            if first_kind != K_TEXT {
                // A chat starts with a text. Anything else starts none and leaves the invite.
                return None;
            }
            self.invites.remove(&id); // one invite, one contact; its keys are gone
            let peer = session.peer_ik.to_vec();
            self.add(session, now);
            return Some(Event { kind: EventKind::NewSession, peer, data });
        }
        let mut tick = self.tick;
        for (peer, list) in self.sessions.iter_mut() {
            for s in list.iter_mut() {
                if !s.tags(now).contains(&tag) || s.seen.contains_key(&msg_id) {
                    continue;
                }
                let Ok((msg_kind, data)) = s.ratchet.decrypt(&payload, &s.ad, now) else { continue };
                s.seen.insert(msg_id, now);
                s.last_recv = now;
                tick = tick.saturating_add(1);
                s.activity = tick;
                self.tick = tick;
                let kind = match msg_kind {
                    K_TEXT => EventKind::Message,
                    K_RECEIPT => EventKind::Receipt,
                    K_REACTION => EventKind::Reaction,
                    K_CLOSE => EventKind::Closed,
                    _ => return None,
                };
                return Some(Event { kind, peer: peer.clone(), data });
            }
        }
        None
    }

    // ---------- saved state ----------
    /// Everything needed to carry on later: open invites and chats. Holds secret keys.
    pub fn export_value(&self) -> Result<Value> {
        Ok(json!({
            "id": h(&self.me.public()?),
            "pq": self.pq,
            "tick": self.tick,
            "invites": self.invites.values().map(|r| json!({
                "invite": h(&r.invite_bytes), "my_addr": h(&r.my_addr), "otk": h(&r.otk_priv[..]),
                "pq_seed": h(&r.pq_seed[..]), "secret": h(&r.secret[..]), "expiry": r.expiry,
            })).collect::<Vec<_>>(),
            "sessions": self.sessions.values().flatten().map(|s| s.to_value()).collect::<Vec<_>>(),
        }))
    }

    /// Rebuilds an inbox from `export_value`. Fails if the state was made by a different identity
    /// or is not exactly what `export_value` writes.
    pub fn import_value(identity: Identity, v: &Value) -> Result<Self> {
        if hx(&v["id"])? != identity.public()? {
            return fail("saved state belongs to a different identity");
        }
        let mut inbox = Self::new(identity, flag(&v["pq"])?);
        // The counter that orders chats by last use goes up by one per chat started or message
        // read; a value near its top is not one this code wrote.
        inbox.tick = num(&v["tick"])?;
        if inbox.tick > MAX_TICK {
            return Err(bad());
        }
        for r in list(&v["invites"])? {
            let invite_bytes = hx(&r["invite"])?;
            let invite = Invite::from_bytes(&invite_bytes).map_err(|_| bad())?;
            let otk_priv = Zeroizing::new(arr::<{ p::P521_PRIV }>(&r["otk"])?);
            let record = InviteRecord {
                invite_bytes,
                my_addr: hx(&r["my_addr"])?,
                otk_priv,
                pq_seed: Zeroizing::new(arr::<{ p::KEM_SEED }>(&r["pq_seed"])?),
                secret: Zeroizing::new(arr::<SECRET_LEN>(&r["secret"])?),
                expiry: num(&r["expiry"])?,
            };
            // The kept halves must belong to the invite they are stored with.
            if p::p521_pub(&record.otk_priv[..]).map_err(|_| bad())? != invite.otk
                || p::kem_ek(&record.pq_seed[..]).map_err(|_| bad())? != invite.pq_ek
                || record.secret[..] != invite.secret
                || record.expiry != invite.expiry
                || record.my_addr != invite.address
            {
                return Err(bad());
            }
            inbox.invites.insert(invite.invite_id, record);
        }
        let my_id = inbox.me.public()?;
        for s in list(&v["sessions"])? {
            let session = Session::from_value(s, &my_id)?;
            if session.activity > inbox.tick {
                return Err(bad());
            }
            let chats = inbox.sessions.entry(session.peer_ik.to_vec()).or_default();
            chats.push(session);
            if chats.len() > MAX_SESSIONS_PER_CONTACT {
                return Err(bad());
            }
        }
        Ok(inbox)
    }

    /// Counts for comparing with the Python model.
    #[doc(hidden)]
    pub fn stats(&self) -> String {
        let per: Vec<String> = self.sessions.values().map(|l| l.len().to_string()).collect();
        format!("invites={} contacts={} sessions={}", self.invites.len(), self.sessions.len(), per.join(","))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const T0: u64 = 1_800_000_000;

    #[test]
    fn a_first_message_that_is_not_a_text_starts_no_chat_and_leaves_the_invite() {
        let mut maker = Inbox::new(Identity::from_seed(&[1; 32]).unwrap(), true);
        let other = Identity::from_seed(&[2; 32]).unwrap();
        let invite = maker.create_invite(&[b'a'; 106], T0).unwrap();
        for kind in [K_CLOSE, K_RECEIPT, K_REACTION, 0x00, 0x55] {
            let (_, memos) = initiate_as(&other, &[b'b'; 106], &invite, kind, b"x", T0 + 60, true).unwrap();
            assert!(memos.iter().all(|m| maker.receive(m, T0 + 120).is_none()), "kind {kind:#04x}");
            assert_eq!((maker.open_invites(), maker.contacts().len()), (1, 0), "kind {kind:#04x}");
        }
        // The same invite still starts a chat with a text.
        let (_, memos) = initiate(&other, &[b'b'; 106], &invite, b"hello", T0 + 60, true).unwrap();
        let events: Vec<Event> = memos.iter().filter_map(|m| maker.receive(m, T0 + 120)).collect();
        assert_eq!(events.len(), 1);
        assert_eq!((events[0].kind.clone(), events[0].data.clone()), (EventKind::NewSession, b"hello".to_vec()));
        assert_eq!((maker.open_invites(), maker.contacts().len()), (0, 1));
    }
}
