# zkw-core: Zignal messaging protocol (Rust, v0.3 and v0.4)

Not audited. Rust implementation of the protocol defined by the Python reference in
`../zkw-ref`. The test vectors pin every derived key, tag, signature and memo byte, so both
implementations must agree exactly.

Two protocols live here, and they cannot read each other:

- **v0.3** (builds 1 to 7): X25519 with ML-KEM-768, memo version 2. Chats made with it keep it.
- **v0.4** (build 8), in `src/v04`: P-521 with ML-KEM-1024, SHA-512, a fresh ML-KEM-1024
  secret mixed into the ratchet as the chat goes on, memo version 3. It is checked against
  the Python model `../zkw-ref/zkw/v04.py`. An outside reviewer has read it (December 2026;
  what they found is fixed), but it has had no independent audit, and the two libraries it
  rests on (`p521`, `ml-kem`) say they have never had one either.

`src/both.rs` holds one profile's chats of both kinds.

## Build and test

```bash
cargo test
```

| Test file | What it checks |
|---|---|
| `tests/vectors.rs` | Byte-for-byte agreement with `../zkw-ref/vectors/test_vectors.json` |
| `tests/protocol.rs` | End to end: invite and cold-contact handshakes, ratchet, out-of-order delivery, replay, tampering, forward secrecy, three-PIN vault (unlock, duress, panic) |
| `tests/persist.rs` | Encrypted save/restore across restarts (mid-conversation, skipped messages, cold contacts, replays), prekey rotation, profile key derivation |
| `tests/old_chats.rs` | v0.3 additions: deleting a chat, ending a chat with a notice, refusing an ML-KEM key that is not in canonical form |
| `tests/v04_primitives.rs`, `v04_invite.rs`, `v04_ratchet.rs` | v0.4, byte for byte against the model's vectors (`tests/v04_*.json`): building blocks, identity and invite, the first exchange's keys, the ratchet's key derivation |
| `tests/v04_session.rs` | v0.4 end to end: invite, first message, messages both ways and out of order, renewal of the post-quantum secret, a second chat with the same contact, invite end, deleting and ending a chat |
| `tests/v04_persist.rs` | v0.4 saved state: a loaded inbox carries on exactly where the saved one was; damaged state is refused or harmless and never crashes |
| `tests/v04_mutations.rs` | v0.4 invites and memos with one bit changed, cut short or made longer: nothing crashes, nothing damaged starts a chat or shows text that was not sent |
| `tests/fuzz_receive.rs`, `tests/fuzz_v04.rs` | Robustness: changed and random memos and invites (and saved chats for v0.4); fails on any panic. `ZKW_FUZZ_ROUNDS` sets how many |
| `tests/both.rs` | One profile with chats of both kinds, on state saved by the build 7 core (`tests/build7_state.json`): old chats carry on, the newer saved form, an older invite is refused, a replaced old chat is read-only, a chat the contact ended |

## Modules

| File | What it does | Python twin |
|---|---|---|
| `src/primitives.rs` | X25519, Ed25519, ML-KEM-768, ChaCha20-Poly1305, HKDF; all protocol labels | `zkw/primitives.py` |
| `src/identity.rs` | Seed-derived identity, signed prekeys, safety number, invite codec | `zkw/identity.py` |
| `src/envelope.rs` | Fixed 512-byte memo format, chunking, reassembly | `zkw/envelope.py` |
| `src/ratchet.rs` | Double Ratchet with header encryption, transactional decrypt | `zkw/ratchet.py` |
| `src/session.rs` | Hybrid PQXDH handshake, sessions, HELLO/BUNDLE flow, inbox, replay protection | `zkw/session.py` |
| `src/vault.rs` | PIN vault (Argon2id, three identical slots: unlock, duress and panic PINs; opens version 1 two-slot vaults) | `zkw/vault.py` |
| `src/persist.rs` | Sealed inbox state (ChaCha20-Poly1305), profile key derivation | — |
| `src/v04/primitives.rs` | v0.4: P-521, ML-KEM-1024, HKDF and HMAC with SHA-512; only compressed P-521 keys are accepted | `zkw/v04.py` |
| `src/v04/invite.rs` | v0.4: seed-derived identity, invite codec, handshake hash and key schedule, safety number, conversation tag | `zkw/v04.py` |
| `src/v04/ratchet.rs` | v0.4: P-521 Double Ratchet with header encryption and the ML-KEM-1024 renewal carried in spare memo space; all-or-nothing encrypt and decrypt | `zkw/v04.py` |
| `src/v04/session.rs` | v0.4: memo envelope, first exchange, chats, inbox, invite end, deleting a chat, saved state | `zkw/v04.py` |
| `src/v04/store.rs` | v0.4: strict reading of saved state | — |
| `src/both.rs` | One profile's chats of both kinds: routing by memo version and key length, saved state version 2 (reads version 1), chats that can no longer be sent in | — |

## Beyond the Python reference

- Message keys, chain keys, header keys and vault keys are zeroized after use and on drop.
- Inbox state can be exported, sealed under a state key and restored after an app restart.
- Used by `../zkw-ffi`, which builds the Swift bindings and the iOS XCFramework.
