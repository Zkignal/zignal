//! P-521 Double Ratchet with encrypted headers, plus two post-quantum renewal lanes.
//!
//! "My lane": I make an ML-KEM-1024 key and send it in pieces in whatever room a message's last
//! memo has left; the other side answers with a ciphertext, also in pieces; I learn the secret
//! last, mix it into my next sending chain and say so in that chain's encrypted headers.
//! "Their lane" is the same with the roles swapped.
//!
//! A port of `Ratchet` in the Python model. `tests/v04_ratchet.rs` checks the key derivation
//! against the model's vectors, and the cross-play test runs this code against the model itself.
//! Receiving is all or nothing: a message that fails changes no state.

use std::collections::{BTreeMap, VecDeque};

use serde_json::{json, Value};
use zeroize::Zeroizing;

use super::primitives as p;
use super::primitives::{KEM_CT, KEM_EK, P521_PUB};
use super::store::{arr, bad, flag, h, hx, list, num, num32, oh, opt_arr, opt_vec, upto};
use crate::envelope::MAX_BODY;
use crate::error::{fail, Error, Result};
use crate::primitives::{aead_open, aead_seal, rand_array};

pub const L_RK: &[u8] = b"zkw/ratchet/rk/v2";
pub const L_MSG: &[u8] = b"zkw/ratchet/msg/v2";
pub const L_HDR: &[u8] = b"zkw/hdr/v2";

/// Skipped-message keys are erased after 14 days of chain time.
pub const SKIP_TTL_S: u64 = 14 * 86_400;
pub const MAX_SKIP: u32 = 200;
pub const MAX_STORED_SKIPPED: usize = 200;
/// The smallest key piece worth sending in spare space.
pub const MIN_CHUNK: usize = 32;
pub const TAG: usize = 16;
pub const NONCE: usize = 12;
/// Ratchet key, previous chain length, message number, count of secrets mixed in.
pub const HEADER_PT_LEN: usize = P521_PUB + 4 + 4 + 4;
pub const ENC_HEADER_LEN: usize = NONCE + HEADER_PT_LEN + TAG;
/// "A piece of my key" and "a piece of my answer to your key".
pub const I_EK: u8 = 1;
pub const I_CT: u8 = 2;
/// Kind, round, offset, length.
pub const ITEM_HEAD: usize = 1 + 4 + 2 + 2;
/// At most this many renewal secrets wait on each side to be mixed in. An honest chat holds one
/// or two: each is mixed in at the next key step. At the limit, further key pieces are ignored,
/// so a contact can't make the saved chat grow without end or fill a step with more secrets
/// than it can take.
pub const MAX_WAITING_SECRETS: usize = 16;

pub type Key = Zeroizing<[u8; 32]>;

fn key(bytes: &[u8]) -> Key {
    let mut k = Zeroizing::new([0u8; 32]);
    k.copy_from_slice(bytes);
    k
}

/// New root key, chain key and next header key from an exchange and any renewal secrets.
pub fn kdf_rk(rk: &[u8], dh_out: &[u8], secrets: &[&[u8]]) -> Result<(Key, Key, Key)> {
    let count = u8::try_from(secrets.len()).map_err(|_| Error::Crypto("too many secrets"))?;
    let mut ikm = Zeroizing::new(Vec::with_capacity(dh_out.len() + 32 * secrets.len()));
    ikm.extend_from_slice(dh_out);
    for s in secrets {
        ikm.extend_from_slice(s);
    }
    let mut info = L_RK.to_vec();
    info.push(count);
    let okm = p::hkdf(&ikm, Some(rk), &info, 96)?;
    Ok((key(&okm[..32]), key(&okm[32..64]), key(&okm[64..])))
}

/// Next chain key and this message's key.
pub fn kdf_ck(ck: &[u8]) -> (Key, Key) {
    (Zeroizing::new(p::hmac32(ck, &[0x02])), Zeroizing::new(p::hmac32(ck, &[0x01])))
}

/// The cipher key and nonce for one message.
pub fn msg_keys(mk: &[u8]) -> Result<(Key, [u8; NONCE])> {
    let okm = p::hkdf(mk, None, L_MSG, 32 + NONCE)?;
    let mut nonce = [0u8; NONCE];
    nonce.copy_from_slice(&okm[32..]);
    Ok((key(&okm[..32]), nonce))
}

/// Collects one 1,568-byte object from pieces. A piece that contradicts bytes already held is
/// ignored.
#[derive(Clone)]
struct Asm {
    buf: Vec<u8>,
    have: Vec<bool>,
}

impl Asm {
    fn new() -> Self {
        Self { buf: vec![0u8; KEM_EK], have: vec![false; KEM_EK] }
    }

    fn put(&mut self, off: usize, data: &[u8]) -> bool {
        if data.is_empty() || off + data.len() > KEM_EK {
            return false;
        }
        for (i, b) in data.iter().enumerate() {
            if self.have[off + i] && self.buf[off + i] != *b {
                return false;
            }
        }
        self.buf[off..off + data.len()].copy_from_slice(data);
        for h in &mut self.have[off..off + data.len()] {
            *h = true;
        }
        true
    }

    fn full(&self) -> bool {
        self.have.iter().all(|h| *h)
    }

    fn held(&self) -> usize {
        self.have.iter().filter(|h| **h).count()
    }

    fn to_value(&self) -> Value {
        let mut bits = vec![0u8; KEM_EK.div_ceil(8)];
        for (i, have) in self.have.iter().enumerate() {
            if *have {
                bits[i / 8] |= 1 << (i % 8);
            }
        }
        json!([h(&self.buf), h(&bits)])
    }

    fn from_value(v: &Value) -> Result<Self> {
        let (buf, bits) = (hx(&v[0])?, hx(&v[1])?);
        if buf.len() != KEM_EK || bits.len() != KEM_EK.div_ceil(8) {
            return Err(bad());
        }
        let have = (0..KEM_EK).map(|i| bits[i / 8] & (1 << (i % 8)) != 0).collect();
        Ok(Self { buf, have })
    }
}

#[derive(Clone)]
struct Skipped {
    hk: Key,
    n: u32,
    mk: Key,
    seen: u64,
}

struct Header {
    dh_pub: [u8; P521_PUB],
    pn: u32,
    n: u32,
    applied: u32,
}

fn open_header(hk: Option<&Key>, enc: &[u8]) -> Option<Header> {
    let hk = hk?;
    let pt = aead_open(&hk[..], &enc[..NONCE], &enc[NONCE..], L_HDR).ok()?;
    if pt.len() != HEADER_PT_LEN {
        return None;
    }
    let num = |i: usize| u32::from_be_bytes([pt[i], pt[i + 1], pt[i + 2], pt[i + 3]]);
    let mut dh_pub = [0u8; P521_PUB];
    dh_pub.copy_from_slice(&pt[..P521_PUB]);
    Some(Header { dh_pub, pn: num(P521_PUB), n: num(P521_PUB + 4), applied: num(P521_PUB + 8) })
}

#[derive(Clone)]
pub struct Ratchet {
    pq: bool,
    dhs: p::P521Secret,
    dhr: Option<[u8; P521_PUB]>,
    rk: Key,
    cks: Option<Key>,
    ckr: Option<Key>,
    hks: Option<Key>,
    hkr: Option<Key>,
    nhks: Option<Key>,
    nhkr: Option<Key>,
    ns: u32,
    nr: u32,
    pn: u32,
    skipped: VecDeque<Skipped>,
    // my lane
    my_round: u32,
    my_seed: Option<Zeroizing<[u8; p::KEM_SEED]>>,
    my_ek: Option<Vec<u8>>,
    my_cur: usize,
    /// Bytes of my key sent at least once.
    my_sent: usize,
    my_acked: bool,
    my_ct: Asm,
    my_ready: BTreeMap<u32, Key>,
    my_applied: u32,
    send_applied: u32,
    // their lane
    th_round: u32,
    th_ek: Asm,
    th_ct: Option<Vec<u8>>,
    th_cur: usize,
    /// Bytes of my answer sent at least once.
    th_sent: usize,
    resend_turn: bool,
    th_pending: BTreeMap<u32, Key>,
    th_applied: u32,
    /// Secrets mixed in so far, both lanes.
    mixes: u32,
}

impl Ratchet {
    fn blank(pq: bool, dhs: p::P521Secret, rk: Key) -> Self {
        Self {
            pq,
            dhs,
            dhr: None,
            rk,
            cks: None,
            ckr: None,
            hks: None,
            hkr: None,
            nhks: None,
            nhkr: None,
            ns: 0,
            nr: 0,
            pn: 0,
            skipped: VecDeque::new(),
            my_round: 0,
            my_seed: None,
            my_ek: None,
            my_cur: 0,
            my_sent: 0,
            my_acked: false,
            my_ct: Asm::new(),
            my_ready: BTreeMap::new(),
            my_applied: 0,
            send_applied: 0,
            th_round: 0,
            th_ek: Asm::new(),
            th_ct: None,
            th_cur: 0,
            th_sent: 0,
            resend_turn: false,
            th_pending: BTreeMap::new(),
            th_applied: 0,
            mixes: 0,
        }
    }

    /// The side that sends the first message. `peer_dh_pub` is the other side's one-time key.
    pub fn init_initiator(sk: &[u8; 32], peer_dh_pub: &[u8], hka: &[u8; 32], nhkb: &[u8; 32], pq: bool) -> Result<Self> {
        p::p521_check(peer_dh_pub)?;
        let dhs = p::p521_gen();
        let (rk, cks, nhks) = kdf_rk(sk, &p::dh(&dhs[..], peer_dh_pub)?[..], &[])?;
        let mut s = Self::blank(pq, dhs, rk);
        let mut dhr = [0u8; P521_PUB];
        dhr.copy_from_slice(peer_dh_pub);
        s.dhr = Some(dhr);
        s.cks = Some(cks);
        s.nhks = Some(nhks);
        s.hks = Some(key(hka));
        s.nhkr = Some(key(nhkb));
        s.new_my_round(0)?;
        Ok(s)
    }

    /// The side that made the invite. `my_dh_priv` is its one-time key.
    pub fn init_responder(sk: &[u8; 32], my_dh_priv: &[u8], hka: &[u8; 32], nhkb: &[u8; 32], pq: bool) -> Result<Self> {
        p::p521_pub(my_dh_priv)?;
        let mut dhs = Zeroizing::new([0u8; p::P521_PRIV]);
        dhs.copy_from_slice(my_dh_priv);
        let mut s = Self::blank(pq, dhs, key(sk));
        s.nhks = Some(key(nhkb));
        s.nhkr = Some(key(hka));
        s.new_my_round(0)?;
        Ok(s)
    }

    fn new_my_round(&mut self, round: u32) -> Result<()> {
        self.my_round = round;
        self.my_cur = 0;
        self.my_sent = 0;
        self.my_acked = false;
        self.my_ct = Asm::new();
        if self.pq {
            let (seed, ek) = p::kem_gen()?;
            self.my_seed = Some(seed);
            self.my_ek = Some(ek);
        }
        Ok(())
    }

    /// Secrets mixed in so far, both lanes.
    pub fn mixes(&self) -> u32 {
        self.mixes
    }

    /// True once this side can send (the invite's maker can't before the first message arrives).
    pub fn can_send(&self) -> bool {
        self.cks.is_some() && self.hks.is_some()
    }

    // ---------- send ----------
    /// Bytes of this object not yet sent once, or None if there is nothing of this kind to send.
    fn unsent(&self, kind: u8) -> Option<usize> {
        if kind == I_CT {
            self.th_ct.as_ref().map(|_| KEM_CT - self.th_sent)
        } else if self.my_acked || self.my_ek.is_none() {
            None
        } else {
            Some(KEM_EK - self.my_sent)
        }
    }

    /// What to put in spare space, first to last: whatever is closest to being fully sent once;
    /// after that, repeats (in case a message was never mined), taking turns.
    fn order(&self) -> Vec<u8> {
        let have: Vec<(usize, u8)> = [I_CT, I_EK].iter().filter_map(|k| self.unsent(*k).map(|u| (u, *k))).collect();
        let mut sorted = have.clone();
        sorted.sort();
        let mut out: Vec<u8> = sorted.iter().filter(|(u, _)| *u > 0).map(|(_, k)| *k).collect();
        let mut again: Vec<u8> = have.iter().filter(|(u, _)| *u == 0).map(|(_, k)| *k).collect();
        if again.len() == 2 && self.resend_turn {
            again.reverse();
        }
        out.extend(again);
        out
    }

    fn take(&mut self, kind: u8, budget: usize) -> Option<Vec<u8>> {
        self.unsent(kind)?;
        if budget < ITEM_HEAD + MIN_CHUNK {
            return None;
        }
        let (src, round, cur) = if kind == I_CT {
            (self.th_ct.as_ref()?, self.th_round, self.th_cur)
        } else {
            (self.my_ek.as_ref()?, self.my_round, self.my_cur)
        };
        let n = (budget - ITEM_HEAD).min(src.len() - cur);
        let next = (cur + n) % src.len();
        let mut item = Vec::with_capacity(ITEM_HEAD + n);
        item.push(kind);
        item.extend_from_slice(&round.to_be_bytes());
        item.extend_from_slice(&(cur as u16).to_be_bytes());
        item.extend_from_slice(&(n as u16).to_be_bytes());
        item.extend_from_slice(&src[cur..cur + n]);
        if kind == I_CT {
            if self.th_sent >= KEM_CT {
                self.resend_turn = !self.resend_turn;
            }
            self.th_cur = next;
            self.th_sent = KEM_CT.min(self.th_sent + n);
        } else {
            if self.my_sent >= KEM_EK {
                self.resend_turn = !self.resend_turn;
            }
            self.my_cur = next;
            self.my_sent = KEM_EK.min(self.my_sent + n);
        }
        Some(item)
    }

    /// `prefix`: bytes that travel in front of this message in the same memos (the first message
    /// only). All or nothing: on an error no state changes.
    pub fn encrypt(&mut self, kind: u8, data: &[u8], ad: &[u8], prefix: usize) -> Result<Vec<u8>> {
        let mut work = self.clone();
        let wire = work.encrypt_inner(kind, data, ad, prefix)?;
        *self = work;
        Ok(wire)
    }

    fn encrypt_inner(&mut self, kind: u8, data: &[u8], ad: &[u8], prefix: usize) -> Result<Vec<u8>> {
        let (cks, hks) = match (&self.cks, &self.hks) {
            (Some(c), Some(h)) => (c.clone(), h.clone()),
            _ => return fail("cannot send before receiving the first message"),
        };
        let base = prefix + ENC_HEADER_LEN + TAG + 2 + data.len();
        let mut budget = if base % MAX_BODY == 0 { 0 } else { MAX_BODY - base % MAX_BODY };
        let mut items: Vec<Vec<u8>> = Vec::new();
        if self.pq {
            for k in self.order() {
                if let Some(item) = self.take(k, budget) {
                    budget -= item.len();
                    items.push(item);
                }
            }
        }
        let mut pt = Zeroizing::new(Vec::with_capacity(2 + data.len() + items.iter().map(|i| i.len()).sum::<usize>()));
        pt.push(kind);
        pt.push(items.len() as u8);
        for item in &items {
            pt.extend_from_slice(item);
        }
        pt.extend_from_slice(data);

        let (next_ck, mk) = kdf_ck(&cks[..]);
        self.cks = Some(next_ck);
        let nonce = rand_array::<NONCE>();
        let mut header = Vec::with_capacity(HEADER_PT_LEN);
        header.extend_from_slice(&p::p521_pub(&self.dhs[..])?);
        header.extend_from_slice(&self.pn.to_be_bytes());
        header.extend_from_slice(&self.ns.to_be_bytes());
        header.extend_from_slice(&self.send_applied.to_be_bytes());
        let mut wire = nonce.to_vec();
        wire.extend_from_slice(&aead_seal(&hks[..], &nonce, &header, L_HDR)?);
        self.ns = self.ns.checked_add(1).ok_or(Error::Crypto("message counter is full"))?;
        let (mkey, mnonce) = msg_keys(&mk[..])?;
        let mut full_ad = ad.to_vec();
        full_ad.extend_from_slice(&wire);
        let body = aead_seal(&mkey[..], &mnonce, &pt, &full_ad)?;
        wire.extend_from_slice(&body);
        Ok(wire)
    }

    // ---------- receive (all or nothing) ----------
    /// Returns (kind, data). `now` is chain time in seconds.
    pub fn decrypt(&mut self, wire: &[u8], ad: &[u8], now: u64) -> Result<(u8, Vec<u8>)> {
        if wire.len() < ENC_HEADER_LEN + TAG + 2 {
            return fail("message too short");
        }
        let mut work = self.clone();
        let out = work.decrypt_inner(&wire[..ENC_HEADER_LEN], &wire[ENC_HEADER_LEN..], ad, now)?;
        *self = work;
        Ok(out)
    }

    /// Erases skipped-message keys older than 14 days of chain time. Run on every sync as well.
    pub fn purge(&mut self, now: u64) {
        self.skipped.retain(|s| now.saturating_sub(s.seen) <= SKIP_TTL_S);
    }

    fn decrypt_inner(&mut self, enc_header: &[u8], ct: &[u8], ad: &[u8], now: u64) -> Result<(u8, Vec<u8>)> {
        self.purge(now);
        let mut full_ad = ad.to_vec();
        full_ad.extend_from_slice(enc_header);

        // A message that was skipped earlier.
        let mut last: Option<(Key, Option<u32>)> = None; // the last header key tried, and the number it showed
        for i in 0..self.skipped.len() {
            let entry = &self.skipped[i];
            let shown = match &last {
                Some((hk, n)) if hk[..] == entry.hk[..] => *n,
                _ => {
                    let n = open_header(Some(&entry.hk), enc_header).map(|h| h.n);
                    last = Some((entry.hk.clone(), n));
                    n
                }
            };
            if shown == Some(entry.n) {
                let (mkey, mnonce) = msg_keys(&entry.mk[..])?;
                let pt = Zeroizing::new(aead_open(&mkey[..], &mnonce, ct, &full_ad)?);
                self.skipped.remove(i);
                return self.plain(&pt);
            }
        }

        let mut step = false;
        let header = match open_header(self.hkr.as_ref(), enc_header) {
            Some(h) => h,
            None => {
                step = true;
                open_header(self.nhkr.as_ref(), enc_header).ok_or(Error::Crypto("header did not decrypt"))?
            }
        };
        if step {
            self.skip(header.pn, now)?;
            self.dh_ratchet(&header.dh_pub, header.applied)?;
        } else if header.applied != self.th_applied {
            return fail("applied count changed inside a chain");
        }
        self.skip(header.n, now)?;
        let ckr = self.ckr.clone().ok_or(Error::Crypto("no receiving chain"))?;
        let (next_ck, mk) = kdf_ck(&ckr[..]);
        self.ckr = Some(next_ck);
        self.nr = self.nr.checked_add(1).ok_or(Error::Crypto("message counter is full"))?;
        let (mkey, mnonce) = msg_keys(&mk[..])?;
        let pt = Zeroizing::new(aead_open(&mkey[..], &mnonce, ct, &full_ad)?);
        self.plain(&pt)
    }

    fn skip(&mut self, until: u32, now: u64) -> Result<()> {
        if until < self.nr {
            return fail("replayed or duplicate message");
        }
        if until - self.nr > MAX_SKIP {
            return fail("too many skipped messages");
        }
        let (Some(mut ckr), Some(hkr)) = (self.ckr.clone(), self.hkr.clone()) else {
            return Ok(());
        };
        while self.nr < until {
            let (next_ck, mk) = kdf_ck(&ckr[..]);
            ckr = next_ck;
            let number = self.nr;
            match self.skipped.iter_mut().find(|s| s.n == number && s.hk[..] == hkr[..]) {
                Some(existing) => {
                    existing.mk = mk;
                    existing.seen = now;
                }
                None => self.skipped.push_back(Skipped { hk: hkr.clone(), n: number, mk, seen: now }),
            }
            self.nr += 1;
            while self.skipped.len() > MAX_STORED_SKIPPED {
                self.skipped.pop_front();
            }
        }
        self.ckr = Some(ckr);
        Ok(())
    }

    fn dh_ratchet(&mut self, dh_pub: &[u8; P521_PUB], applied: u32) -> Result<()> {
        p::p521_check(dh_pub)?;
        if applied < self.th_applied {
            return fail("applied count went back");
        }
        let mut theirs: Vec<Key> = Vec::new();
        for i in self.th_applied..applied {
            theirs.push(self.th_pending.remove(&i).ok_or(Error::Crypto("secret announced that we do not hold"))?);
        }
        self.th_applied = applied;
        self.pn = self.ns;
        self.ns = 0;
        self.nr = 0;
        self.hks = self.nhks.clone();
        self.hkr = self.nhkr.clone();
        self.dhr = Some(*dh_pub);
        let refs: Vec<&[u8]> = theirs.iter().map(|k| &k[..]).collect();
        let (rk, ckr, nhkr) = kdf_rk(&self.rk[..], &p::dh(&self.dhs[..], dh_pub)?[..], &refs)?;
        self.rk = rk;
        self.ckr = Some(ckr);
        self.nhkr = Some(nhkr);

        self.dhs = p::p521_gen();
        let mine: Vec<Key> = std::mem::take(&mut self.my_ready).into_values().collect();
        let count = u32::try_from(mine.len()).map_err(|_| Error::Crypto("too many secrets"))?;
        self.my_applied = self.my_applied.checked_add(count).ok_or(Error::Crypto("secret counter is full"))?;
        self.send_applied = self.my_applied;
        let refs: Vec<&[u8]> = mine.iter().map(|k| &k[..]).collect();
        let (rk, cks, nhks) = kdf_rk(&self.rk[..], &p::dh(&self.dhs[..], dh_pub)?[..], &refs)?;
        self.rk = rk;
        self.cks = Some(cks);
        self.nhks = Some(nhks);
        // A count for display only; it stops at its top instead of wrapping.
        self.mixes = self.mixes.saturating_add(u32::try_from(theirs.len()).unwrap_or(u32::MAX)).saturating_add(count);
        Ok(())
    }

    fn plain(&mut self, pt: &[u8]) -> Result<(u8, Vec<u8>)> {
        if pt.len() < 2 {
            return fail("empty plaintext");
        }
        let (kind, count) = (pt[0], pt[1]);
        if count > 2 {
            return fail("too many key pieces");
        }
        let mut o = 2;
        let mut items: Vec<(u8, u32, usize, &[u8])> = Vec::new();
        for _ in 0..count {
            if o + ITEM_HEAD > pt.len() {
                return fail("bad key piece");
            }
            let item_kind = pt[o];
            let round = u32::from_be_bytes([pt[o + 1], pt[o + 2], pt[o + 3], pt[o + 4]]);
            let off = usize::from(u16::from_be_bytes([pt[o + 5], pt[o + 6]]));
            let n = usize::from(u16::from_be_bytes([pt[o + 7], pt[o + 8]]));
            o += ITEM_HEAD;
            if (item_kind != I_EK && item_kind != I_CT) || n == 0 || off + n > KEM_EK || o + n > pt.len() {
                return fail("bad key piece");
            }
            items.push((item_kind, round, off, &pt[o..o + n]));
            o += n;
        }
        if self.pq {
            for (item_kind, round, off, data) in items {
                self.on_item(item_kind, round, off, data)?;
            }
        }
        Ok((kind, pt[o..].to_vec()))
    }

    fn on_item(&mut self, item_kind: u8, round: u32, off: usize, data: &[u8]) -> Result<()> {
        if item_kind == I_EK {
            if self.th_pending.len() >= MAX_WAITING_SECRETS {
                // Enough of their rounds wait for them to say they mixed them in.
                return Ok(());
            }
            if self.th_round.checked_add(1) == Some(round) && self.th_ct.is_some() {
                // They moved on: they hold our answer for the last round.
                self.th_round = round;
                self.th_ek = Asm::new();
                self.th_ct = None;
                self.th_cur = 0;
                self.th_sent = 0;
            }
            if round == self.th_round && self.th_ct.is_none() && self.th_ek.put(off, data) && self.th_ek.full() {
                if !p::kem_ek_ok(&self.th_ek.buf) {
                    // The key check failed: forget it and wait for a good one.
                    self.th_ek = Asm::new();
                    return Ok(());
                }
                let (ct, ss) = p::kem_encaps(&self.th_ek.buf)?;
                self.th_ct = Some(ct);
                self.th_cur = 0;
                self.th_sent = 0;
                self.th_pending.insert(round, ss);
            }
        } else if round == self.my_round && self.my_sent >= KEM_EK && self.my_ready.len() < MAX_WAITING_SECRETS {
            // An answer can only exist once the whole key has left this phone. Anything earlier
            // is not an answer to it and is ignored, like every other wrong key piece.
            if let Some(seed) = self.my_seed.clone() {
                self.my_acked = true;
                if self.my_ct.put(off, data) && self.my_ct.full() {
                    let ss = p::kem_decaps(&seed[..], &self.my_ct.buf)?;
                    self.my_ready.insert(round, ss);
                    let next = round.checked_add(1).ok_or(Error::Crypto("round counter is full"))?;
                    self.new_my_round(next)?;
                }
            }
        }
        Ok(())
    }

    // ---------- saved state ----------
    /// Everything needed to carry on later. Holds secret keys.
    pub(crate) fn to_value(&self) -> Value {
        let k = |x: &Option<Key>| oh(x.as_ref().map(|k| &k[..]));
        let rounds = |m: &BTreeMap<u32, Key>| m.iter().map(|(r, key)| json!([r, h(&key[..])])).collect::<Vec<_>>();
        json!({
            "pq": self.pq,
            "dhs": h(&self.dhs[..]),
            "dhr": oh(self.dhr.as_ref().map(|d| &d[..])),
            "rk": h(&self.rk[..]),
            "cks": k(&self.cks), "ckr": k(&self.ckr), "hks": k(&self.hks), "hkr": k(&self.hkr),
            "nhks": k(&self.nhks), "nhkr": k(&self.nhkr),
            "ns": self.ns, "nr": self.nr, "pn": self.pn,
            "skipped": self.skipped.iter().map(|s| json!([h(&s.hk[..]), s.n, h(&s.mk[..]), s.seen])).collect::<Vec<_>>(),
            "my_round": self.my_round,
            "my_seed": oh(self.my_seed.as_ref().map(|s| &s[..])),
            "my_ek": oh(self.my_ek.as_deref()),
            "my_cur": self.my_cur, "my_sent": self.my_sent, "my_acked": self.my_acked,
            "my_ct": self.my_ct.to_value(),
            "my_ready": rounds(&self.my_ready),
            "my_applied": self.my_applied, "send_applied": self.send_applied,
            "th_round": self.th_round,
            "th_ek": self.th_ek.to_value(),
            "th_ct": oh(self.th_ct.as_deref()),
            "th_cur": self.th_cur, "th_sent": self.th_sent, "resend_turn": self.resend_turn,
            "th_pending": rounds(&self.th_pending),
            "th_applied": self.th_applied,
            "mixes": self.mixes,
        })
    }

    /// Rebuilds a ratchet from `to_value`. Refuses anything it could not have written.
    pub(crate) fn from_value(v: &Value) -> Result<Self> {
        let k = |x: &Value| -> Result<Option<Key>> { Ok(opt_arr::<32>(x)?.map(Zeroizing::new)) };
        let rounds = |x: &Value| -> Result<BTreeMap<u32, Key>> {
            let mut m = BTreeMap::new();
            for e in list(x)? {
                m.insert(num32(&e[0])?, Zeroizing::new(arr::<32>(&e[1])?));
            }
            Ok(m)
        };
        let dhs = Zeroizing::new(arr::<{ p::P521_PRIV }>(&v["dhs"])?);
        p::p521_pub(&dhs[..]).map_err(|_| bad())?;
        let dhr = opt_arr::<P521_PUB>(&v["dhr"])?;
        if let Some(d) = &dhr {
            p::p521_check(d).map_err(|_| bad())?;
        }
        let mut skipped = VecDeque::new();
        for e in list(&v["skipped"])? {
            skipped.push_back(Skipped {
                hk: Zeroizing::new(arr::<32>(&e[0])?),
                n: num32(&e[1])?,
                mk: Zeroizing::new(arr::<32>(&e[2])?),
                seen: num(&e[3])?,
            });
        }
        if skipped.len() > MAX_STORED_SKIPPED {
            return Err(bad());
        }
        let pq = flag(&v["pq"])?;
        let my_seed = opt_arr::<{ p::KEM_SEED }>(&v["my_seed"])?.map(Zeroizing::new);
        let my_ek = opt_vec(&v["my_ek"], KEM_EK)?;
        if pq && (my_seed.is_none() || my_ek.is_none()) {
            return Err(bad());
        }
        // The public half that is being sent must be the one this seed makes.
        if let (Some(seed), Some(ek)) = (&my_seed, &my_ek) {
            if p::kem_ek(&seed[..]).map_err(|_| bad())? != *ek {
                return Err(bad());
            }
        }
        let th_ct = opt_vec(&v["th_ct"], KEM_CT)?;
        Ok(Self {
            pq,
            dhs,
            dhr,
            rk: Zeroizing::new(arr::<32>(&v["rk"])?),
            cks: k(&v["cks"])?,
            ckr: k(&v["ckr"])?,
            hks: k(&v["hks"])?,
            hkr: k(&v["hkr"])?,
            nhks: k(&v["nhks"])?,
            nhkr: k(&v["nhkr"])?,
            ns: num32(&v["ns"])?,
            nr: num32(&v["nr"])?,
            pn: num32(&v["pn"])?,
            skipped,
            my_round: num32(&v["my_round"])?,
            my_seed,
            my_ek,
            my_cur: upto(&v["my_cur"], KEM_EK - 1)?,
            my_sent: upto(&v["my_sent"], KEM_EK)?,
            my_acked: flag(&v["my_acked"])?,
            my_ct: Asm::from_value(&v["my_ct"])?,
            my_ready: rounds(&v["my_ready"])?,
            my_applied: num32(&v["my_applied"])?,
            send_applied: num32(&v["send_applied"])?,
            th_round: num32(&v["th_round"])?,
            th_ek: Asm::from_value(&v["th_ek"])?,
            th_ct,
            th_cur: upto(&v["th_cur"], KEM_CT - 1)?,
            th_sent: upto(&v["th_sent"], KEM_CT)?,
            resend_turn: flag(&v["resend_turn"])?,
            th_pending: rounds(&v["th_pending"])?,
            th_applied: num32(&v["th_applied"])?,
            mixes: num32(&v["mixes"])?,
        })
    }

    /// The numbers that decide what is sent and mixed in, for comparing with the Python model.
    #[doc(hidden)]
    pub fn stats(&self) -> String {
        format!(
            "ns={} nr={} pn={} my_round={} my_cur={} my_sent={} my_acked={} my_ct={} my_ready={} my_applied={} send_applied={} \
             th_round={} th_ek={} th_ct={} th_cur={} th_sent={} turn={} th_pending={} th_applied={} mixes={} skipped={}",
            self.ns,
            self.nr,
            self.pn,
            self.my_round,
            self.my_cur,
            self.my_sent,
            u8::from(self.my_acked),
            self.my_ct.held(),
            self.my_ready.len(),
            self.my_applied,
            self.send_applied,
            self.th_round,
            self.th_ek.held(),
            u8::from(self.th_ct.is_some()),
            self.th_cur,
            self.th_sent,
            u8::from(self.resend_turn),
            self.th_pending.len(),
            self.th_applied,
            self.mixes,
            self.skipped.len()
        )
    }
}

#[cfg(test)]
mod tests {
    //! What a misbehaving contact can do with key pieces of its own making. These need a message
    //! built by hand, so they sit here; the other ratchet tests are in tests/v04_ratchet.rs.
    use super::*;

    const AD: &[u8] = b"both identity keys and addresses";
    const T0: u64 = 1_800_000_000;

    fn pair() -> (Ratchet, Ratchet) {
        let (sk, hka, nhkb) = ([1u8; 32], [2u8; 32], [3u8; 32]);
        let b_priv = p::p521_gen();
        let a = Ratchet::init_initiator(&sk, &p::p521_pub(&b_priv[..]).unwrap(), &hka, &nhkb, true).unwrap();
        let b = Ratchet::init_responder(&sk, &b_priv[..], &hka, &nhkb, true).unwrap();
        (a, b)
    }

    /// What `encrypt_inner` does, with key pieces of the sender's choosing.
    fn forge(s: &mut Ratchet, items: &[Vec<u8>], data: &[u8]) -> Vec<u8> {
        let (cks, hks) = (s.cks.clone().unwrap(), s.hks.clone().unwrap());
        let mut pt = vec![1u8, items.len() as u8];
        for i in items {
            pt.extend_from_slice(i);
        }
        pt.extend_from_slice(data);
        let (next_ck, mk) = kdf_ck(&cks[..]);
        s.cks = Some(next_ck);
        let nonce = rand_array::<NONCE>();
        let mut header = Vec::new();
        header.extend_from_slice(&p::p521_pub(&s.dhs[..]).unwrap());
        header.extend_from_slice(&s.pn.to_be_bytes());
        header.extend_from_slice(&s.ns.to_be_bytes());
        header.extend_from_slice(&s.send_applied.to_be_bytes());
        let mut wire = nonce.to_vec();
        wire.extend_from_slice(&aead_seal(&hks[..], &nonce, &header, L_HDR).unwrap());
        s.ns += 1;
        let (mkey, mnonce) = msg_keys(&mk[..]).unwrap();
        let mut full_ad = AD.to_vec();
        full_ad.extend_from_slice(&wire);
        wire.extend_from_slice(&aead_seal(&mkey[..], &mnonce, &pt, &full_ad).unwrap());
        wire
    }

    fn item(kind: u8, round: u32, body: &[u8]) -> Vec<u8> {
        let mut i = vec![kind];
        i.extend_from_slice(&round.to_be_bytes());
        i.extend_from_slice(&0u16.to_be_bytes());
        i.extend_from_slice(&(body.len() as u16).to_be_bytes());
        i.extend_from_slice(body);
        i
    }

    #[test]
    fn answers_to_a_key_that_never_left_this_phone_are_ignored() {
        let (mut contact, mut me) = pair();
        assert_eq!(me.my_sent, 0);
        // 128 messages with two made-up answers each: before the fix this filled 256 waiting
        // secrets and every message after the next key step failed for good.
        for n in 0..128u32 {
            let wire = forge(&mut contact, &[item(I_CT, 0, &[7; KEM_CT]), item(I_CT, 1, &[9; KEM_CT])], b"hi");
            assert_eq!(me.decrypt(&wire, AD, T0).unwrap(), (1, b"hi".to_vec()), "message {n}");
        }
        assert_eq!((me.my_ready.len(), me.my_round, me.my_acked), (0, 0, false));
        // The chat carries on through the next key step, both ways.
        let reply = me.encrypt(1, b"reply", AD, 0).unwrap();
        assert_eq!(contact.decrypt(&reply, AD, T0).unwrap().1, b"reply");
        let next = contact.encrypt(1, b"after the step", AD, 0).unwrap();
        assert_eq!(me.decrypt(&next, AD, T0).unwrap().1, b"after the step");
        let back = me.encrypt(1, b"and back", AD, 0).unwrap();
        assert_eq!(contact.decrypt(&back, AD, T0).unwrap().1, b"and back");
    }

    #[test]
    fn made_up_answers_to_a_key_that_was_sent_stop_at_the_limit() {
        let (mut contact, mut me) = pair();
        // The chat is open both ways first.
        let first = contact.encrypt(1, b"first", AD, 0).unwrap();
        me.decrypt(&first, AD, T0).unwrap();
        for round in 0..(MAX_WAITING_SECRETS as u32 + 8) {
            // I send until my whole key for this round has left; the contact never reads it and
            // answers with bytes of its own.
            let mut guard = 0;
            while me.my_sent < KEM_EK {
                me.encrypt(1, b"m", AD, 0).unwrap();
                guard += 1;
                assert!(guard < 50);
            }
            let before = me.my_round;
            let wire = forge(&mut contact, &[item(I_CT, before, &[round as u8; KEM_CT])], b"x");
            me.decrypt(&wire, AD, T0).unwrap();
            if (round as usize) < MAX_WAITING_SECRETS {
                assert_eq!(me.my_round, before + 1, "round {round} is taken");
            } else {
                assert_eq!(me.my_round, before, "round {round} is ignored at the limit");
            }
        }
        assert_eq!(me.my_ready.len(), MAX_WAITING_SECRETS);
        // The next key step takes them all and my receiving side still works.
        let mine = me.encrypt(1, b"mine", AD, 0).unwrap();
        contact.decrypt(&mine, AD, T0).unwrap();
        let next = contact.encrypt(1, b"after the step", AD, 0).unwrap();
        assert_eq!(me.decrypt(&next, AD, T0).unwrap().1, b"after the step");
        assert!(me.my_ready.is_empty());
    }

    #[test]
    fn keys_that_are_never_mixed_in_stop_at_the_limit() {
        let (mut contact, mut me) = pair();
        for round in 0..300u32 {
            let (_, ek) = p::kem_gen().unwrap();
            let wire = forge(&mut contact, &[item(I_EK, round, &ek)], b"k");
            assert_eq!(me.decrypt(&wire, AD, T0).unwrap().1, b"k");
        }
        assert_eq!(me.th_pending.len(), MAX_WAITING_SECRETS);
        let size = me.to_value().to_string().len();
        assert!(size < 20_000, "saved chat is {size} bytes");
        // Text still arrives, and the saved chat loads.
        let wire = forge(&mut contact, &[], b"still here");
        assert_eq!(me.decrypt(&wire, AD, T0).unwrap().1, b"still here");
        assert!(Ratchet::from_value(&me.to_value()).is_ok());
    }
}
