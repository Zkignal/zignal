//! Identity, invite and key schedule of build 8 against the Python model (tests/v04_invite_vectors.json).

use serde_json::Value;
use zkw_core::v04::invite as i;
use zkw_core::v04::primitives as p;

fn v() -> Value {
    serde_json::from_str(include_str!("v04_invite_vectors.json")).unwrap()
}
fn h(x: &Value) -> Vec<u8> {
    hex::decode(x.as_str().unwrap()).unwrap()
}
fn list<'a>(v: &'a Value, key: &str) -> &'a Vec<Value> {
    let l = v[key].as_array().unwrap();
    assert!(!l.is_empty(), "no vectors for {key}");
    l
}

#[test]
fn sizes_and_rules_match_the_model() {
    let c = &v()["constants"];
    assert_eq!(c["INVITE_FIXED"].as_u64().unwrap() as usize, i::INVITE_FIXED);
    assert_eq!(c["ADDR_FIELD"].as_u64().unwrap() as usize, i::ADDR_FIELD);
    assert_eq!(c["ID_PT_LEN"].as_u64().unwrap() as usize, i::ID_PT_LEN);
    assert_eq!(c["INIT_HEAD"].as_u64().unwrap() as usize, i::INIT_HEAD);
    assert_eq!(c["INVITE_LIFE_S"].as_u64().unwrap(), i::INVITE_LIFE_S);
    assert_eq!(c["INVITE_SEND_MARGIN_S"].as_u64().unwrap(), i::INVITE_SEND_MARGIN_S);
}

#[test]
fn identity_matches_the_model() {
    let v = v();
    for c in list(&v, "identity") {
        assert_eq!(i::Identity::from_seed(&h(&c["seed"])).unwrap().public().unwrap().to_vec(), h(&c["pub"]));
    }
    for n in list(&v, "identity_short_seed_lengths") {
        assert!(i::Identity::from_seed(&vec![7u8; n.as_u64().unwrap() as usize]).is_err());
    }
}

#[test]
fn invites_match_the_model_in_both_directions() {
    let v = v();
    for c in list(&v, "invite") {
        let bytes = h(&c["bytes"]);
        let inv = i::Invite::from_bytes(&bytes).unwrap();
        assert_eq!(inv.address, h(&c["address"]));
        assert_eq!(inv.ik.to_vec(), h(&c["ik"]));
        assert_eq!(inv.otk.to_vec(), h(&c["otk"]));
        assert_eq!(inv.pq_ek, h(&c["pq_ek"]));
        assert_eq!(inv.secret.to_vec(), h(&c["secret"]));
        assert_eq!(inv.expiry, c["expiry"].as_u64().unwrap());
        assert_eq!(inv.invite_id.to_vec(), h(&c["invite_id"]));
        assert_eq!(inv.to_bytes().unwrap(), bytes);
        assert_eq!(bytes.len(), i::INVITE_FIXED + inv.address.len());
    }
}

#[test]
fn every_invite_the_model_refuses_is_refused() {
    let v = v();
    for c in list(&v, "invite_bad") {
        assert!(i::Invite::from_bytes(&h(&c["bytes"])).is_err(), "accepted: {}", c["what"].as_str().unwrap());
    }
    // One bit changed anywhere in a good invite: it parses to something else or is refused, and
    // never to the same invite. (The handshake hash covers the bytes, so a changed invite that
    // still parses can't start a chat; that is tested with the first message.)
    let good = h(&v["invite"][0]["bytes"]);
    let original = i::Invite::from_bytes(&good).unwrap();
    for pos in (0..good.len()).step_by(7) {
        let mut b = good.clone();
        b[pos] ^= 0x10;
        if let Ok(changed) = i::Invite::from_bytes(&b) {
            assert!(changed != original, "bit flip at {pos} gave the same invite");
        }
    }
    // An invite this code could not have parsed is not written either.
    let mut inv = original.clone();
    inv.address.clear();
    assert!(inv.to_bytes().is_err());
    inv.address = vec![1u8; i::ADDR_FIELD + 1];
    assert!(inv.to_bytes().is_err());
}

#[test]
fn key_schedule_matches_the_model() {
    let v = v();
    for c in list(&v, "th0") {
        assert_eq!(i::th0(&h(&c["invite"]), &h(&c["head"])).unwrap().to_vec(), h(&c["out"]));
    }
    for c in list(&v, "th") {
        assert_eq!(i::th(&h(&c["invite"]), &h(&c["head"]), &h(&c["enc_id"])).unwrap().to_vec(), h(&c["out"]));
    }
    for c in list(&v, "id_key") {
        let (key, nonce) = i::id_key(&h(&c["dh3"]), &h(&c["ss"]), &h(&c["secret"]), &h(&c["th0"])).unwrap();
        assert_eq!(key.to_vec(), h(&c["key"]));
        assert_eq!(nonce.to_vec(), h(&c["nonce"]));
    }
    for c in list(&v, "handshake_kdf") {
        let k = i::handshake_kdf(&h(&c["dh1"]), &h(&c["dh2"]), &h(&c["dh3"]), &h(&c["ss"]), &h(&c["secret"]), &h(&c["th"])).unwrap();
        assert_eq!(k.sk.to_vec(), h(&c["sk"]));
        assert_eq!(k.hka.to_vec(), h(&c["hka"]));
        assert_eq!(k.nhkb.to_vec(), h(&c["nhkb"]));
        assert_eq!(k.conv_key.to_vec(), h(&c["conv_key"]));
    }
    for c in list(&v, "ad") {
        let out = i::ad(&h(&c["th"]), &h(&c["ik_init"]), &h(&c["ik_resp"]), &h(&c["addr_init"]), &h(&c["addr_resp"])).unwrap();
        assert_eq!(out, h(&c["out"]));
    }
    for c in list(&v, "safety") {
        assert_eq!(i::safety_number(&h(&c["th"])), c["number"].as_str().unwrap());
    }
    for c in list(&v, "conv_tag") {
        assert_eq!(i::conv_tag(&h(&c["conv_key"]), c["epoch"].as_u64().unwrap() as u32).to_vec(), h(&c["tag"]));
    }
}

#[test]
fn an_invite_made_here_is_read_back() {
    let id = i::Identity::from_seed(&[9u8; 32]).unwrap();
    let otk = p::p521_gen();
    let (_seed, ek) = p::kem_gen().unwrap();
    let inv = i::Invite {
        address: vec![b'u'; 106],
        ik: id.public().unwrap(),
        otk: p::p521_pub(&otk[..]).unwrap(),
        pq_ek: ek,
        secret: [3u8; 32],
        expiry: 1_800_000_000,
        invite_id: [5u8; 16],
    };
    let bytes = inv.to_bytes().unwrap();
    assert_eq!(bytes.len(), 1870);
    assert!(i::Invite::from_bytes(&bytes).unwrap() == inv);
}
