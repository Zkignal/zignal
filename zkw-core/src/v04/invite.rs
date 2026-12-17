//! Identity, the invite, and the key schedule of the first exchange.
//!
//! Byte for byte the same as the Python model; see `tests/v04_invite.rs`.

use zeroize::Zeroizing;

use super::primitives as p;
use super::primitives::{KEM_CT, KEM_EK, P521_PUB};
use crate::error::{fail, Error, Result};

pub const L_IDENTITY: &[u8] = b"zkw/identity/v2";
pub const L_TH0: &[u8] = b"zkw/th0/v2";
pub const L_TH: &[u8] = b"zkw/th/v2";
pub const L_INIT_ID: &[u8] = b"zkw/init-identity/v2";
pub const L_HS: &[u8] = b"zkw/handshake/v2";
pub const L_AD: &[u8] = b"zkw/ad/v2";
pub const L_CONVTAG: &[u8] = b"zkw/convtag/v1";
pub const L_SAFETY: &[u8] = b"zkw/safety/v2";

pub const DAY: u64 = 86_400;
/// An invite lives 7 days, with no grace after its end.
pub const INVITE_LIFE_S: u64 = 7 * DAY;
/// The sender stops using an invite an hour before it ends. A transaction expires after about
/// 50 minutes, so a first message is mined before the invite ends or never.
pub const INVITE_SEND_MARGIN_S: u64 = 3600;

pub const INVITE_MAGIC: &[u8; 4] = b"ZWI2";
pub const ADDR_FIELD: usize = 256;
pub const SECRET_LEN: usize = 32;
pub const INVITE_ID_LEN: usize = 16;
pub const INVITE_FIXED: usize = 4 + 2 + P521_PUB + P521_PUB + KEM_EK + SECRET_LEN + 8 + INVITE_ID_LEN;
pub const ID_PT_LEN: usize = P521_PUB + 2 + ADDR_FIELD;
pub const INIT_HEAD: usize = INVITE_ID_LEN + P521_PUB + KEM_CT;

/// The long-term messaging key: a P-521 key made from the profile's seed.
pub struct Identity {
    private: p::P521Secret,
}

impl Identity {
    pub fn from_seed(seed: &[u8]) -> Result<Self> {
        if seed.len() < 32 {
            return fail("seed too short");
        }
        Ok(Self { private: p::p521_from_seed(seed, L_IDENTITY)? })
    }

    pub fn public(&self) -> Result<[u8; P521_PUB]> {
        p::p521_pub(&self.private[..])
    }

    pub(crate) fn private(&self) -> &[u8] {
        &self.private[..]
    }
}

/// What travels to the other person. Holds no private key.
#[derive(Clone, PartialEq, Eq)]
pub struct Invite {
    pub address: Vec<u8>,
    pub ik: [u8; P521_PUB],
    pub otk: [u8; P521_PUB],
    pub pq_ek: Vec<u8>,
    pub secret: [u8; SECRET_LEN],
    pub expiry: u64,
    pub invite_id: [u8; INVITE_ID_LEN],
}

impl Invite {
    pub fn to_bytes(&self) -> Result<Vec<u8>> {
        if self.address.is_empty() || self.address.len() > ADDR_FIELD || self.pq_ek.len() != KEM_EK {
            return fail("bad invite length");
        }
        let mut out = Vec::with_capacity(INVITE_FIXED + self.address.len());
        out.extend_from_slice(INVITE_MAGIC);
        out.extend_from_slice(&(self.address.len() as u16).to_be_bytes());
        out.extend_from_slice(&self.address);
        out.extend_from_slice(&self.ik);
        out.extend_from_slice(&self.otk);
        out.extend_from_slice(&self.pq_ek);
        out.extend_from_slice(&self.secret);
        out.extend_from_slice(&self.expiry.to_be_bytes());
        out.extend_from_slice(&self.invite_id);
        Ok(out)
    }

    /// Refuses anything that is not exactly an invite: wrong start, wrong length, a key that is
    /// not a compressed point on the curve, an ML-KEM key with an out-of-range number.
    pub fn from_bytes(b: &[u8]) -> Result<Self> {
        if b.len() < 6 || &b[..4] != INVITE_MAGIC {
            return fail("not an invite");
        }
        let alen = usize::from(u16::from_be_bytes([b[4], b[5]]));
        if alen == 0 || alen > ADDR_FIELD || b.len() != INVITE_FIXED + alen {
            return fail("bad invite length");
        }
        let mut o = 6;
        let mut take = |n: usize| {
            let part = &b[o..o + n];
            o += n;
            part
        };
        let address = take(alen).to_vec();
        let ik: [u8; P521_PUB] = take(P521_PUB).try_into().map_err(|_| Error::Crypto("bad invite length"))?;
        let otk: [u8; P521_PUB] = take(P521_PUB).try_into().map_err(|_| Error::Crypto("bad invite length"))?;
        let pq_ek = take(KEM_EK).to_vec();
        let secret: [u8; SECRET_LEN] = take(SECRET_LEN).try_into().map_err(|_| Error::Crypto("bad invite length"))?;
        let expiry = u64::from_be_bytes(take(8).try_into().map_err(|_| Error::Crypto("bad invite length"))?);
        let invite_id: [u8; INVITE_ID_LEN] = take(INVITE_ID_LEN).try_into().map_err(|_| Error::Crypto("bad invite length"))?;
        p::p521_check(&ik)?;
        p::p521_check(&otk)?;
        if !p::kem_ek_ok(&pq_ek) {
            return fail("bad ML-KEM key in invite");
        }
        Ok(Self { address, ik, otk, pq_ek, secret, expiry, invite_id })
    }
}

/// What the maker of an invite keeps until it is used or ends. Erased whole, at once.
pub struct InviteRecord {
    pub invite_bytes: Vec<u8>,
    pub my_addr: Vec<u8>,
    pub otk_priv: p::P521Secret,
    pub pq_seed: Zeroizing<[u8; p::KEM_SEED]>,
    pub secret: Zeroizing<[u8; SECRET_LEN]>,
    pub expiry: u64,
}

// ---------- key schedule ----------
/// Hash of the invite and the first message's open part.
pub fn th0(invite_bytes: &[u8], head: &[u8]) -> Result<[u8; 64]> {
    Ok(p::sha512(&[L_TH0, &p::lp(invite_bytes)?, head]))
}

/// Hash of everything both phones saw: the invite and the whole first message.
pub fn th(invite_bytes: &[u8], head: &[u8], enc_id: &[u8]) -> Result<[u8; 64]> {
    Ok(p::sha512(&[L_TH, &p::lp(invite_bytes)?, head, enc_id]))
}

fn joined(parts: &[&[u8]]) -> Zeroizing<Vec<u8>> {
    let mut ikm = Zeroizing::new(Vec::with_capacity(parts.iter().map(|x| x.len()).sum()));
    for part in parts {
        ikm.extend_from_slice(part);
    }
    ikm
}

/// The key and nonce that hide the sender's identity key and address in the first message.
pub fn id_key(dh3: &[u8], ss: &[u8], secret: &[u8], th0: &[u8]) -> Result<(Zeroizing<[u8; 32]>, [u8; 12])> {
    let okm = p::hkdf(&joined(&[dh3, ss, secret]), Some(th0), L_INIT_ID, 44)?;
    let mut key = Zeroizing::new([0u8; 32]);
    key.copy_from_slice(&okm[..32]);
    let mut nonce = [0u8; 12];
    nonce.copy_from_slice(&okm[32..]);
    Ok((key, nonce))
}

pub struct HandshakeKeys {
    pub sk: Zeroizing<[u8; 32]>,
    pub hka: Zeroizing<[u8; 32]>,
    pub nhkb: Zeroizing<[u8; 32]>,
    pub conv_key: Zeroizing<[u8; 32]>,
}

/// The chat's first keys from the three exchanges, the ML-KEM secret and the invite secret,
/// salted with the hash of the whole handshake.
pub fn handshake_kdf(dh1: &[u8], dh2: &[u8], dh3: &[u8], ss: &[u8], secret: &[u8], th: &[u8]) -> Result<HandshakeKeys> {
    let okm = p::hkdf(&joined(&[dh1, dh2, dh3, ss, secret]), Some(th), L_HS, 128)?;
    let part = |i: usize| {
        let mut k = Zeroizing::new([0u8; 32]);
        k.copy_from_slice(&okm[i * 32..(i + 1) * 32]);
        k
    };
    Ok(HandshakeKeys { sk: part(0), hka: part(1), nhkb: part(2), conv_key: part(3) })
}

/// The data every message of the chat is bound to.
pub fn ad(th: &[u8], ik_init: &[u8], ik_resp: &[u8], addr_init: &[u8], addr_resp: &[u8]) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    out.extend_from_slice(L_AD);
    out.extend_from_slice(th);
    out.extend_from_slice(ik_init);
    out.extend_from_slice(ik_resp);
    out.extend_from_slice(&p::lp(addr_init)?);
    out.extend_from_slice(&p::lp(addr_resp)?);
    Ok(out)
}

/// 60 digits over the whole handshake. Both phones hold the same value or the chat never starts.
pub fn safety_number(th: &[u8]) -> String {
    let digest = p::sha512(&[L_SAFETY, th]);
    let groups: Vec<String> = digest[..60]
        .chunks_exact(5)
        .map(|c| {
            let n = c.iter().fold(0u64, |acc, b| (acc << 8) | u64::from(*b));
            format!("{:05}", n % 100_000)
        })
        .collect();
    groups.join(" ")
}

/// The 8-byte tag that marks a chat's memos for one day.
pub fn conv_tag(conv_key: &[u8], epoch: u32) -> [u8; 8] {
    let mut data = Vec::with_capacity(L_CONVTAG.len() + 4);
    data.extend_from_slice(L_CONVTAG);
    data.extend_from_slice(&epoch.to_be_bytes());
    let mut out = [0u8; 8];
    out.copy_from_slice(&p::hmac32(conv_key, &data)[..8]);
    out
}
