//! Robustness: nothing that reaches the core from outside may make it panic.
//!
//! Memos come from anyone who knows one of our addresses, and invites from any QR code or
//! pasted text. A panic inside the app's bridge (zkw-ffi) would poison the lock around the
//! inbox: every later call would fail until the app restarts, and the same memo would stop it
//! again after the restart. This test feeds mutated real memos and invites, and random bytes,
//! into `Inbox::receive` and `Invite::from_bytes`, and fails on any panic, printing the input.
//! A fifth of the rounds change only a few bytes in a real memo's body, so they get past the
//! header checks into decryption and the handshake.
//! Deterministic (fixed seed). No extra crates.
//!
//! `cargo test` runs 10,000 rounds; for a longer run:
//!     ZKW_FUZZ_ROUNDS=200000 cargo test --release --test fuzz_receive

use std::panic::{catch_unwind, resume_unwind, AssertUnwindSafe};

use zkw_core::envelope::MEMO_LEN;
use zkw_core::{Identity, Inbox, Invite};

const NOW: u64 = 1_790_000_000;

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

fn id(c: u8) -> Identity {
    Identity::from_seed(&[c; 32]).unwrap()
}

fn rounds() -> usize {
    let default = if cfg!(debug_assertions) { 10_000 } else { 200_000 };
    std::env::var("ZKW_FUZZ_ROUNDS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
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
                // Type, tag, part number, number of parts, message ID or body length.
                if m.len() >= 25 {
                    let i = 4 + rng.below(21);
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
fn no_memo_or_invite_makes_the_core_panic() {
    // Bob has an open chat with Alice; Carol has an invite out that nobody has answered, so a
    // first message for it reaches the whole handshake.
    let mut alice = Inbox::new(id(b'A'), NOW);
    let mut bob = Inbox::new(id(b'B'), NOW);
    let mut carol = Inbox::new(id(b'C'), NOW);
    let bob_invite = bob.create_invite(b"utest1bob-address");
    let carol_invite = carol.create_invite(b"utest1carol-address");
    let invites = vec![bob_invite.to_bytes().unwrap(), carol_invite.to_bytes().unwrap()];

    let mut memos: Vec<Vec<u8>> = Vec::new();
    let first = alice
        .start_from_invite(&bob_invite, b"utest1alice-address", &"hello ".repeat(150))
        .unwrap();
    for m in &first {
        assert!(m.len() == MEMO_LEN);
        bob.receive(m, NOW);
    }
    assert_eq!(bob.sessions.len(), 1, "the chat should be open");
    memos.extend(first);
    let bob_key = bob.me.sig_pub();
    let alice_key = alice.me.sig_pub();
    memos.extend(alice.sessions.get_mut(&bob_key).unwrap().send_text("one", NOW).unwrap());
    memos.extend(
        alice
            .sessions
            .get_mut(&bob_key)
            .unwrap()
            .send_text(&"two ".repeat(200), NOW)
            .unwrap(),
    );
    memos.extend(
        bob.sessions
            .get_mut(&alice_key)
            .unwrap()
            .send_text("reply", NOW)
            .unwrap(),
    );
    memos.extend(
        alice
            .start_from_invite(&carol_invite, b"utest1alice-address-2", "for carol")
            .unwrap(),
    );
    memos.extend(alice.send_hello(b"utest1alice-address-3").unwrap());

    let mut rng = Rng(0x5A16_0A11_2026_1130);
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
            3 | 4 => {
                // A real memo with only its body changed (a few bytes): the header, the tag and
                // the message ID stay right, so decryption and the handshake are reached.
                let mut m = memos[rng.below(memos.len())].clone();
                for _ in 0..1 + rng.below(8) {
                    let i = 25 + rng.below(MEMO_LEN - 25);
                    m[i] ^= 1 + rng.below(255) as u8;
                }
                m
            }
            2 => {
                let invite = &invites[rng.below(invites.len())];
                let changed = mutate(&mut rng, invite);
                guarded("Invite::from_bytes", round, &changed, || {
                    let _ = Invite::from_bytes(&changed);
                });
                continue;
            }
            _ => {
                let pick = rng.below(memos.len());
                let mut m = mutate(&mut rng, &memos[pick]);
                if rng.below(2) == 0 {
                    // Keep a real memo's size, so most rounds reach past the length check.
                    m.resize(MEMO_LEN, 0);
                }
                m
            }
        };
        let target = if rng.below(2) == 0 { &mut bob } else { &mut carol };
        guarded("Inbox::receive", round, &input, || {
            let _ = target.receive(&input, now);
        });
    }
    eprintln!("{total} rounds, no panic");
}
