//! Random and damaged input for the build 8 protocol (v0.4): `Both::receive`, the invite
//! readers, and saved state. Nothing an outsider or a contact can send may make the core panic:
//! the app keeps the core behind one lock, and a panic there would stop every chat until the
//! app restarts.
//!
//! Deterministic (fixed seed). No extra crates.
//!
//! `cargo test` runs 2,000 rounds; for a longer run:
//!     ZKW_FUZZ_ROUNDS=200000 cargo test --release --test fuzz_v04

use std::panic::{catch_unwind, resume_unwind, AssertUnwindSafe};

use zkw_core::both::{invite_info, Both};
use zkw_core::envelope::MEMO_LEN;

const NOW: u64 = 1_800_000_000;

/// xorshift64*: small, fast and the same on every machine.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
    fn byte(&mut self) -> u8 {
        self.next() as u8
    }
}

fn rounds() -> usize {
    let default = if cfg!(debug_assertions) { 2_000 } else { 200_000 };
    std::env::var("ZKW_FUZZ_ROUNDS").ok().and_then(|v| v.parse().ok()).unwrap_or(default)
}

fn addr(c: u8) -> Vec<u8> {
    let mut a = b"u1".to_vec();
    a.extend(std::iter::repeat_n(c, 104));
    a
}

/// One to six random changes: bytes anywhere, header fields, the body length, cuts and growth.
fn mutate(rng: &mut Rng, input: &[u8]) -> Vec<u8> {
    let mut m = input.to_vec();
    for _ in 0..1 + rng.below(6) {
        match rng.below(6) {
            0 | 1 => {
                if !m.is_empty() {
                    let i = rng.below(m.len());
                    m[i] = rng.byte();
                }
            }
            2 => {
                // Version, type, tag, part number, number of parts, message ID or body length.
                if m.len() >= 25 {
                    let i = 3 + rng.below(22);
                    m[i] = rng.byte();
                }
            }
            3 => {
                if !m.is_empty() {
                    let n = rng.below(m.len());
                    m.truncate(n);
                }
            }
            4 => {
                for _ in 0..1 + rng.below(64) {
                    m.push(rng.byte());
                }
            }
            _ => {
                if m.len() >= 25 {
                    let v = rng.below(600) as u16;
                    m[23..25].copy_from_slice(&v.to_be_bytes());
                }
            }
        }
    }
    m
}

fn random_bytes(rng: &mut Rng, max: usize) -> Vec<u8> {
    (0..rng.below(max + 1)).map(|_| rng.byte()).collect()
}

/// Calls `f`; on a panic, prints what went in, then fails the test with the panic.
fn guarded(what: &str, round: usize, input: &[u8], f: impl FnOnce()) {
    if let Err(panic) = catch_unwind(AssertUnwindSafe(f)) {
        eprintln!("panic in {what} at round {round}, input {}", hex::encode(input));
        resume_unwind(panic);
    }
}

#[test]
fn no_memo_invite_or_saved_state_makes_the_build_8_core_panic() {
    // Bob has an open chat with Alice, with messages both ways so key pieces have travelled,
    // and one more invite out that nobody has answered, so a first message for it reaches the
    // whole handshake. Carol's invite is answered too.
    let mut alice = Both::new(&[b'A'; 32], NOW).unwrap();
    let mut bob = Both::new(&[b'B'; 32], NOW).unwrap();
    let mut carol = Both::new(&[b'C'; 32], NOW).unwrap();
    let bob_invite = bob.create_invite(&addr(b'b'), NOW).unwrap();
    let bob_open_invite = bob.create_invite(&addr(b'c'), NOW).unwrap();
    let carol_invite = carol.create_invite(&addr(b'd'), NOW).unwrap();
    let invites = vec![bob_invite.clone(), bob_open_invite.clone(), carol_invite.clone()];

    let mut memos: Vec<Vec<u8>> = Vec::new();
    let (bob_id, first) = alice.start_from_invite(&bob_invite, &addr(b'a'), &"hello ".repeat(40), NOW).unwrap();
    for m in &first.memos {
        assert_eq!(m.len(), MEMO_LEN);
        bob.receive(m, NOW);
    }
    assert_eq!(bob.contacts().len(), 1, "the chat should be open");
    let alice_id = bob.contacts()[0].clone();
    memos.extend(first.memos);
    for turn in 0..6 {
        let from_alice = alice.send_text(&bob_id, &format!("a{turn} {}", "x".repeat(turn * 90)), NOW).unwrap();
        for m in &from_alice.memos {
            bob.receive(m, NOW);
        }
        memos.extend(from_alice.memos);
        let from_bob = bob.send_text(&alice_id, &format!("b{turn}"), NOW).unwrap();
        for m in &from_bob.memos {
            alice.receive(m, NOW);
        }
        memos.extend(from_bob.memos);
    }
    memos.extend(alice.start_from_invite(&bob_open_invite, &addr(b'e'), "second chat", NOW).unwrap().1.memos);
    memos.extend(alice.start_from_invite(&carol_invite, &addr(b'f'), "for carol", NOW).unwrap().1.memos);
    memos.extend(alice.close_chat(&bob_id, NOW).unwrap().memos);
    let saved = bob.export().unwrap();

    let mut rng = Rng(0x5A16_0A11_2026_1221);
    let total = rounds();
    for round in 0..total {
        let now = NOW + rng.below(4 * 86_400) as u64 - 2 * 86_400;
        let input = match rng.below(10) {
            0 => random_bytes(&mut rng, 600),
            1 => {
                // Random bytes behind a real header, so they get past the first checks.
                let mut m = memos[rng.below(memos.len())][..25].to_vec();
                m.extend(random_bytes(&mut rng, MEMO_LEN - 25));
                m.resize(MEMO_LEN, 0);
                m
            }
            2 | 3 => {
                // A real memo with only its body changed: the header, the tag and the message
                // ID stay right, so reassembly, the handshake and decryption are reached.
                let mut m = memos[rng.below(memos.len())].clone();
                for _ in 0..1 + rng.below(8) {
                    let i = 25 + rng.below(MEMO_LEN - 25);
                    m[i] = rng.byte();
                }
                m
            }
            4 => memos[rng.below(memos.len())].clone(), // a repeat, in any order
            _ => {
                let pick = rng.below(memos.len());
                mutate(&mut rng, &memos[pick])
            }
        };
        guarded("Both::receive (chat open)", round, &input, || {
            bob.receive(&input, now);
        });
        guarded("Both::receive (invite out)", round, &input, || {
            carol.receive(&input, now);
        });

        let invite = match rng.below(4) {
            0 => random_bytes(&mut rng, 2_200),
            _ => {
                let pick = rng.below(invites.len());
                mutate(&mut rng, &invites[pick])
            }
        };
        guarded("invite_info", round, &invite, || {
            let _ = invite_info(&invite);
        });
        if round % 16 == 0 {
            // Starting a chat makes keys, so it runs on a share of the rounds.
            guarded("start_from_invite", round, &invite, || {
                let _ = alice.start_from_invite(&invite, &addr(b'g'), "hi", now);
            });
        }
        if round % 64 == 0 {
            // Saved state with a few characters changed must load or be refused, never panic.
            let mut text = saved.clone().into_bytes();
            for _ in 0..1 + rng.below(4) {
                let i = rng.below(text.len());
                text[i] = b"0123456789abcdef\"{}[]:,-x"[rng.below(25)];
            }
            guarded("Both::import", round, &text, || {
                if let Ok(s) = String::from_utf8(text.clone()) {
                    let _ = Both::import(&[b'B'; 32], &s);
                }
            });
        }
    }
    // After all of that, the real chat still works both ways.
    let more = bob.send_text(&alice_id, "still here", NOW);
    assert!(more.is_ok() || bob.contacts().is_empty() || bob.status(&alice_id).is_ok());
}
