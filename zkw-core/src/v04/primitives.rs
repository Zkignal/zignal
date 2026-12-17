//! Primitives for the build 8 protocol.
//!
//! Every function gives the same bytes as the Python model (`zignal_build8_model.py`).
//! `tests/v04_primitives.rs` checks that against `tests/v04_vectors.json`, which the model wrote.

use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use ml_kem::array::Array;
use ml_kem::kem::Decapsulate;
use ml_kem::{ml_kem_1024, KeyExport, Seed, TryKeyInit, B32};
use p521::elliptic_curve::sec1::ToSec1Point;
use sha2::{Digest, Sha512};
use zeroize::{Zeroize, Zeroizing};

use crate::error::{fail, Error, Result};
use crate::primitives::rand_array;

/// A compressed point: one byte, 02 or 03, then the 66-byte x coordinate.
pub const P521_PUB: usize = 67;
pub const P521_PRIV: usize = 66;
pub const P521_SS: usize = 66;
pub const KEM_EK: usize = 1568;
pub const KEM_CT: usize = 1568;
pub const KEM_SEED: usize = 64;
pub const KEM_SS: usize = 32;
const KEM_Q: u16 = 3329;

pub type P521Secret = Zeroizing<[u8; P521_PRIV]>;
pub type KemSecret = Zeroizing<[u8; KEM_SS]>;

// ---------- hashing ----------
/// HKDF-SHA-512. No salt means the standard's all-zero salt.
pub fn hkdf(ikm: &[u8], salt: Option<&[u8]>, info: &[u8], len: usize) -> Result<Zeroizing<Vec<u8>>> {
    let mut out = Zeroizing::new(vec![0u8; len]);
    Hkdf::<Sha512>::new(salt, ikm).expand(info, &mut out).map_err(|_| Error::Crypto("hkdf length"))?;
    Ok(out)
}

/// HMAC-SHA-512, first 32 bytes.
pub fn hmac32(key: &[u8], data: &[u8]) -> [u8; 32] {
    let mut mac = <Hmac<Sha512> as Mac>::new_from_slice(key).expect("HMAC accepts a key of any length");
    mac.update(data);
    let full = mac.finalize().into_bytes();
    let mut out = [0u8; 32];
    out.copy_from_slice(&full[..32]);
    out
}

pub fn sha512(parts: &[&[u8]]) -> [u8; 64] {
    let mut h = Sha512::new();
    for p in parts {
        h.update(p);
    }
    h.finalize().into()
}

/// The bytes with their length in front (4 bytes, big-endian).
pub fn lp(b: &[u8]) -> Result<Vec<u8>> {
    let n = u32::try_from(b.len()).map_err(|_| Error::Crypto("too long"))?;
    let mut out = Vec::with_capacity(4 + b.len());
    out.extend_from_slice(&n.to_be_bytes());
    out.extend_from_slice(b);
    Ok(out)
}

// ---------- P-521 ----------
fn secret_key(private: &[u8]) -> Result<p521::SecretKey> {
    if private.len() != P521_PRIV {
        return fail("bad private key length");
    }
    // Refuses zero and anything at or above the curve's order.
    p521::SecretKey::from_slice(private).map_err(|_| Error::Crypto("bad private key"))
}

/// A new private key: 66 random bytes cut to 521 bits, drawn again until in range.
pub fn p521_gen() -> P521Secret {
    loop {
        let mut cand = Zeroizing::new(rand_array::<P521_PRIV>());
        cand[0] &= 0x01;
        if p521::SecretKey::from_slice(&cand[..]).is_ok() {
            return cand;
        }
    }
}

pub fn p521_pub(private: &[u8]) -> Result<[u8; P521_PUB]> {
    let point = secret_key(private)?.public_key().to_sec1_point(true);
    point.as_bytes().try_into().map_err(|_| Error::Crypto("bad public key"))
}

/// Only a compressed point on the curve is accepted: 67 bytes starting with 02 or 03.
///
/// The length and first byte are checked here because the library alone would also take the
/// uncompressed (04) and "compact" (05) forms (spec, finding 16).
pub fn p521_check(public: &[u8]) -> Result<p521::PublicKey> {
    if public.len() != P521_PUB || (public[0] != 0x02 && public[0] != 0x03) {
        return fail("bad public key");
    }
    p521::PublicKey::from_sec1_bytes(public).map_err(|_| Error::Crypto("bad public key"))
}

pub fn dh(private: &[u8], public: &[u8]) -> Result<Zeroizing<[u8; P521_SS]>> {
    let sk = secret_key(private)?;
    let pk = p521_check(public)?;
    let shared = sk.diffie_hellman(&pk);
    let mut out = Zeroizing::new([0u8; P521_SS]);
    out.copy_from_slice(shared.raw_secret_bytes());
    if out.iter().fold(0u8, |acc, b| acc | b) == 0 {
        return fail("bad DH output");
    }
    Ok(out)
}

/// A private key from a seed and a label, the same on every run.
pub fn p521_from_seed(seed: &[u8], label: &[u8]) -> Result<P521Secret> {
    let mut info = Vec::with_capacity(label.len() + 1);
    info.extend_from_slice(label);
    info.push(0);
    let last = info.len() - 1;
    for ctr in 0..=255u8 {
        info[last] = ctr;
        let okm = hkdf(seed, Some(b"zkw"), &info, P521_PRIV)?;
        let mut cand = Zeroizing::new([0u8; P521_PRIV]);
        cand.copy_from_slice(&okm);
        cand[0] &= 0x01;
        if p521::SecretKey::from_slice(&cand[..]).is_ok() {
            return Ok(cand);
        }
    }
    fail("no key from seed")
}

// ---------- ML-KEM-1024 ----------
/// FIPS 203 section 7.2: every 12-bit number in the key must be below q = 3329.
pub fn kem_ek_ok(ek: &[u8]) -> bool {
    if ek.len() != KEM_EK {
        return false;
    }
    ek[..KEM_EK - 32].chunks_exact(3).all(|c| {
        let a = u16::from(c[0]) | (u16::from(c[1] & 0x0F) << 8);
        let b = u16::from(c[1] >> 4) | (u16::from(c[2]) << 4);
        a < KEM_Q && b < KEM_Q
    })
}

fn decapsulation_key(seed: &[u8]) -> Result<ml_kem_1024::DecapsulationKey> {
    let seed: Seed = Array::try_from(seed).map_err(|_| Error::Crypto("bad ML-KEM seed"))?;
    Ok(ml_kem_1024::DecapsulationKey::from_seed(seed))
}

/// The public (encapsulation) key that belongs to a 64-byte seed.
pub fn kem_ek(seed: &[u8]) -> Result<Vec<u8>> {
    Ok(decapsulation_key(seed)?.encapsulation_key().to_bytes().to_vec())
}

/// Returns (seed, encapsulation key). Only the 64-byte seed is stored.
pub fn kem_gen() -> Result<(Zeroizing<[u8; KEM_SEED]>, Vec<u8>)> {
    let seed = Zeroizing::new(rand_array::<KEM_SEED>());
    let ek = kem_ek(&seed[..])?;
    Ok((seed, ek))
}

/// Returns (ciphertext, shared secret).
pub fn kem_encaps(ek: &[u8]) -> Result<(Vec<u8>, KemSecret)> {
    let m = Zeroizing::new(rand_array::<32>());
    kem_encaps_derand(ek, &m)
}

/// `kem_encaps` with its 32 random bytes passed in. Private on purpose: a value used twice, or
/// one an attacker can guess, gives the secret away.
fn kem_encaps_derand(ek: &[u8], m: &[u8; 32]) -> Result<(Vec<u8>, KemSecret)> {
    if !kem_ek_ok(ek) {
        return fail("bad ML-KEM key");
    }
    let key = ml_kem_1024::EncapsulationKey::new_from_slice(ek).map_err(|_| Error::Crypto("bad ML-KEM key"))?;
    let mut m: B32 = Array::from(*m);
    let (ct, mut ss) = key.encapsulate_deterministic(&m);
    m.as_mut_slice().zeroize();
    let mut out = Zeroizing::new([0u8; KEM_SS]);
    out.copy_from_slice(&ss);
    ss.as_mut_slice().zeroize();
    Ok((ct.to_vec(), out))
}

pub fn kem_decaps(seed: &[u8], ct: &[u8]) -> Result<KemSecret> {
    if ct.len() != KEM_CT {
        return fail("bad ML-KEM ciphertext length");
    }
    let mut ss =
        decapsulation_key(seed)?.decapsulate_slice(ct).map_err(|_| Error::Crypto("bad ML-KEM ciphertext length"))?;
    let mut out = Zeroizing::new([0u8; KEM_SS]);
    out.copy_from_slice(&ss);
    ss.as_mut_slice().zeroize();
    Ok(out)
}
