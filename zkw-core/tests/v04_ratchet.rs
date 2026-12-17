//! The build 8 ratchet: key derivation against the Python model (tests/v04_ratchet_vectors.json)
//! and its rules run Rust against Rust. The message-by-message comparison with the model itself
//! is the cross-play test (examples/v04_ratchet_harness.rs).

use serde_json::Value;
use zkw_core::envelope::MAX_BODY;
use zkw_core::v04::primitives as p;
use zkw_core::v04::ratchet::{self as r, Ratchet};

fn v() -> Value {
    serde_json::from_str(include_str!("v04_ratchet_vectors.json")).unwrap()
}
fn h(x: &Value) -> Vec<u8> {
    hex::decode(x.as_str().unwrap()).unwrap()
}

/// A small fixed generator, so every run takes the same path.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
    fn bytes(&mut self, n: usize) -> Vec<u8> {
        (0..n).map(|_| self.next() as u8).collect()
    }
}

const AD: &[u8] = b"both identity keys and addresses";
const T0: u64 = 1_800_000_000;

fn pair(pq: bool) -> (Ratchet, Ratchet) {
    let (sk, hka, nhkb) = ([1u8; 32], [2u8; 32], [3u8; 32]);
    let b_priv = p::p521_gen();
    let a = Ratchet::init_initiator(&sk, &p::p521_pub(&b_priv[..]).unwrap(), &hka, &nhkb, pq).unwrap();
    let b = Ratchet::init_responder(&sk, &b_priv[..], &hka, &nhkb, pq).unwrap();
    (a, b)
}

#[test]
fn key_derivation_and_sizes_match_the_model() {
    let v = v();
    let c = &v["constants"];
    assert_eq!(c["ENC_HEADER_LEN"].as_u64().unwrap() as usize, r::ENC_HEADER_LEN);
    assert_eq!(c["HEADER_PT_LEN"].as_u64().unwrap() as usize, r::HEADER_PT_LEN);
    assert_eq!(c["ITEM_HEAD"].as_u64().unwrap() as usize, r::ITEM_HEAD);
    assert_eq!(c["MIN_CHUNK"].as_u64().unwrap() as usize, r::MIN_CHUNK);
    assert_eq!(c["MAX_SKIP"].as_u64().unwrap() as u32, r::MAX_SKIP);
    assert_eq!(c["MAX_STORED_SKIPPED"].as_u64().unwrap() as usize, r::MAX_STORED_SKIPPED);
    assert_eq!(c["SKIP_TTL_S"].as_u64().unwrap(), r::SKIP_TTL_S);
    assert_eq!(c["MAX_BODY"].as_u64().unwrap() as usize, MAX_BODY);
    for c in v["kdf_rk"].as_array().unwrap() {
        let secrets: Vec<Vec<u8>> = c["secrets"].as_array().unwrap().iter().map(h).collect();
        let refs: Vec<&[u8]> = secrets.iter().map(|s| s.as_slice()).collect();
        let (rk, ck, nhk) = r::kdf_rk(&h(&c["rk"]), &h(&c["dh"]), &refs).unwrap();
        assert_eq!((rk.to_vec(), ck.to_vec(), nhk.to_vec()), (h(&c["rk2"]), h(&c["ck"]), h(&c["nhk"])));
    }
    for c in v["kdf_ck"].as_array().unwrap() {
        let (next, mk) = r::kdf_ck(&h(&c["ck"]));
        assert_eq!((next.to_vec(), mk.to_vec()), (h(&c["next"]), h(&c["mk"])));
    }
    for c in v["msg_keys"].as_array().unwrap() {
        let (key, nonce) = r::msg_keys(&h(&c["mk"])).unwrap();
        assert_eq!((key.to_vec(), nonce.to_vec()), (h(&c["key"]), h(&c["nonce"])));
    }
}

#[test]
fn the_invites_maker_cannot_send_before_the_first_message() {
    let (mut a, mut b) = pair(true);
    assert!(a.can_send() && !b.can_send());
    let before = b.stats();
    assert!(b.encrypt(1, b"too early", AD, 0).is_err());
    assert_eq!(b.stats(), before);
    let w = a.encrypt(1, b"hello", AD, 0).unwrap();
    assert_eq!(b.decrypt(&w, AD, T0).unwrap(), (1, b"hello".to_vec()));
    assert!(b.can_send());
    let w = b.encrypt(1, b"hi", AD, 0).unwrap();
    assert_eq!(a.decrypt(&w, AD, T0).unwrap(), (1, b"hi".to_vec()));
}

#[test]
fn taking_turns_reads_every_message_and_mixes_in_new_secrets() {
    for pq in [true, false] {
        let (mut a, mut b) = pair(pq);
        let mut rng = Rng(0x5EED_0001);
        for i in 0..130u64 {
            let len = [20usize, 60, 140, 3, 0, 300][rng.below(6) as usize];
            let text = rng.bytes(len);
            let (from, to) = if i % 2 == 0 { (&mut a, &mut b) } else { (&mut b, &mut a) };
            let w = from.encrypt(1, &text, AD, 0).unwrap();
            assert_eq!(to.decrypt(&w, AD, T0 + i * 60).unwrap(), (1, text));
        }
        // The side that received last can be ahead by the pair it has just mixed in.
        assert!(a.mixes().abs_diff(b.mixes()) <= 2, "the two sides drifted apart: {} and {}", a.mixes(), b.mixes());
        if pq {
            assert!(a.mixes() >= 4, "only {} secrets mixed in after 130 messages", a.mixes());
        } else {
            assert_eq!((a.mixes(), b.mixes()), (0, 0));
        }
    }
}

#[test]
fn lost_late_and_repeated_messages() {
    let (mut a, mut b) = pair(true);
    let mut rng = Rng(0x5EED_0002);
    let mut waiting: Vec<(bool, Vec<u8>, Vec<u8>)> = Vec::new(); // (to b?, wire, text)
    let mut a_turn = true;
    let (mut read, mut lost) = (0, 0);
    let w = a.encrypt(1, b"first", AD, 0).unwrap();
    assert!(b.decrypt(&w, AD, T0).is_ok());
    for i in 0..220u64 {
        let now = T0 + i * 90;
        if rng.below(10) < 4 {
            a_turn = !a_turn;
        }
        let len = rng.below(200) as usize;
        let text = rng.bytes(len);
        let w = if a_turn { a.encrypt(1, &text, AD, 0) } else { b.encrypt(1, &text, AD, 0) }.unwrap();
        if rng.below(100) < 8 {
            lost += 1; // never mined
        } else {
            waiting.push((a_turn, w, text));
        }
        // deliver some of what is waiting, in a mixed order
        while waiting.len() > rng.below(6) as usize {
            let (to_b, w, text) = waiting.swap_remove(rng.below(waiting.len() as u64) as usize);
            let dest = if to_b { &mut b } else { &mut a };
            assert_eq!(dest.decrypt(&w, AD, now).unwrap(), (1, text));
            read += 1;
            let before = dest.stats();
            assert!(dest.decrypt(&w, AD, now).is_err(), "a repeat was read");
            assert_eq!(dest.stats(), before, "a refused repeat changed state");
        }
    }
    assert!(read > 150 && lost > 5);
    assert!(a.mixes() > 0, "renewal stopped when messages were lost");
}

#[test]
fn skipped_messages_two_hundred_allowed_then_refused() {
    let (mut a, mut b) = pair(false);
    let wires: Vec<Vec<u8>> = (0..202).map(|i| a.encrypt(1, &[i as u8], AD, 0).unwrap()).collect();
    let mut far = b.clone();
    let before = far.stats();
    assert!(far.decrypt(&wires[201], AD, T0).is_err(), "201 skipped messages were allowed");
    assert_eq!(far.stats(), before);
    assert_eq!(b.decrypt(&wires[200], AD, T0).unwrap(), (1, vec![200u8]));
    // the 200 skipped ones still read, each once
    assert_eq!(b.decrypt(&wires[7], AD, T0).unwrap(), (1, vec![7u8]));
    assert!(b.decrypt(&wires[7], AD, T0).is_err());
    assert_eq!(b.decrypt(&wires[0], AD, T0).unwrap(), (1, vec![0u8]));
    assert_eq!(b.decrypt(&wires[201], AD, T0).unwrap(), (1, vec![201u8]));
}

#[test]
fn skipped_message_keys_are_erased_after_fourteen_days() {
    let (mut a, mut b) = pair(false);
    let w0 = a.encrypt(1, b"late", AD, 0).unwrap();
    let w1 = a.encrypt(1, b"on time", AD, 0).unwrap();
    assert!(b.decrypt(&w1, AD, T0).is_ok());
    let mut just_inside = b.clone();
    assert_eq!(just_inside.decrypt(&w0, AD, T0 + r::SKIP_TTL_S).unwrap(), (1, b"late".to_vec()));
    let mut just_outside = b.clone();
    assert!(just_outside.decrypt(&w0, AD, T0 + r::SKIP_TTL_S + 1).is_err());
    // a sync with no message erases them too
    b.purge(T0 + r::SKIP_TTL_S + 1);
    assert!(b.stats().ends_with("skipped=0"));
    assert!(b.decrypt(&w0, AD, T0).is_err());
}

#[test]
fn a_damaged_message_is_refused_and_changes_nothing() {
    let (mut a, mut b) = pair(true);
    let first = a.encrypt(1, b"hello", AD, 0).unwrap();
    assert!(b.decrypt(&first, AD, T0).is_ok());
    let back = b.encrypt(1, b"hello back", AD, 0).unwrap();
    assert!(a.decrypt(&back, AD, T0).is_ok());
    let w = a.encrypt(1, &[0x41; 300], AD, 0).unwrap(); // a new chain: the header carries a new key
    let before = b.stats();
    let mut tried = 0;
    for pos in (0..w.len()).step_by(3) {
        let mut bad = w.clone();
        bad[pos] ^= 1 << (pos % 8);
        assert!(b.decrypt(&bad, AD, T0).is_err(), "a bit flip at byte {pos} was accepted");
        tried += 1;
    }
    assert!(tried > 150);
    assert!(b.decrypt(&w, b"other chat", T0).is_err(), "the wrong chat's data was accepted");
    assert!(b.decrypt(&w[..w.len() - 1], AD, T0).is_err());
    assert!(b.decrypt(&w[..r::ENC_HEADER_LEN + r::TAG + 1], AD, T0).is_err());
    assert!(b.decrypt(&[], AD, T0).is_err());
    assert_eq!(b.stats(), before, "a refused message changed state");
    assert_eq!(b.decrypt(&w, AD, T0).unwrap(), (1, vec![0x41; 300]));
}

#[test]
fn key_pieces_use_only_the_room_the_last_memo_has_left() {
    let (mut a, _b) = pair(true);
    for len in [0usize, 20, 140, 362, 363, 480, 900] {
        let w = a.encrypt(1, &vec![7u8; len], AD, 0).unwrap();
        let memos_without_pieces = (r::ENC_HEADER_LEN + r::TAG + 2 + len).div_ceil(MAX_BODY);
        assert_eq!(w.len().div_ceil(MAX_BODY), memos_without_pieces, "a key piece cost an extra memo at {len} bytes");
    }
}

#[test]
fn bad_start_keys_are_refused() {
    let (sk, hka, nhkb) = ([1u8; 32], [2u8; 32], [3u8; 32]);
    let good = p::p521_pub(&p::p521_gen()[..]).unwrap();
    let mut uncompressed_tag = good;
    uncompressed_tag[0] = 0x04;
    assert!(Ratchet::init_initiator(&sk, &uncompressed_tag, &hka, &nhkb, true).is_err());
    assert!(Ratchet::init_initiator(&sk, &good[..66], &hka, &nhkb, true).is_err());
    assert!(Ratchet::init_responder(&sk, &[0u8; 66], &hka, &nhkb, true).is_err());
    assert!(Ratchet::init_responder(&sk, &[1u8; 65], &hka, &nhkb, true).is_err());
}
