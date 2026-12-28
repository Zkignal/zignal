# zkw reference implementation (protocol v0.3)
Not audited. Reference only; do not use with real funds or secrets.

Python reference for Zignal, an end-to-end encrypted messenger over Zcash memos. Its job:
prove the design works and pin down exact bytes, so other implementations (the Rust core in
`../zkw-core`) can be checked against `vectors/test_vectors.json`.

## Run
```
python3 -m unittest -v          # 46 tests
python3 -m vectors.generate     # regenerate vectors (only after a deliberate protocol change)
python3 -m vectors.generate_v04 # the same for the build 8 model (writes into ../zkw-core/tests)
```
Needs Python 3.11+ and `cryptography` >= 47 (for ML-KEM); the build 8 model needs >= 50
(ML-KEM-1024 beside P-521). Nothing else.

`zkw/v04.py` is the model of build 8's protocol (v0.4: P-521 with ML-KEM-1024). It is one file
on its own and shares no code with the v0.3 files beside it; the two protocols cannot read each
other. The rest of this page describes v0.3.

## Layout
| File | What it does |
|---|---|
| `zkw/primitives.py` | Wrappers over pyca/cryptography: X25519, Ed25519, ML-KEM-768, ChaCha20-Poly1305, HKDF. All protocol labels live here. |
| `zkw/identity.py` | Seed-derived identity, signed prekeys, safety number, QR/link invite codec |
| `zkw/envelope.py` | Fixed 512-byte memo format, chunking, reassembly |
| `zkw/ratchet.py` | Double Ratchet with header encryption; transactional decrypt; persistence |
| `zkw/session.py` | Hybrid PQXDH handshake, sessions, cold HELLO/BUNDLE flow, inbox router, replay protection |
| `zkw/vault.py` | PIN vault (Argon2id, three identical slots: unlock, duress and panic PINs; opens version 1 two-slot vaults) |
| `zkw/v04.py` | Build 8's protocol (v0.4) as a model: invite, first exchange, ratchet with post-quantum renewal, inbox, deleting a chat |
| `tests/test_protocol.py` | End-to-end and unit tests |
| `tests/test_v04.py` | Tests for the build 8 model |
| `vectors/` | Deterministic vectors for the ports (`generate_v04.py`: the build 8 model's) |

## What the tests prove
- Invite (QR) and cold-contact (HELLO, BUNDLE, INIT) flows both work end to end
- 25 rounds of back-and-forth with ratchet steps; out-of-order delivery; long messages chunked
- Replayed messages and replayed handshakes are ignored; invites are single-use
- A tampered memo is rejected and leaves session state untouched
- A third party with their own keys can't read anything
- Forward secrecy: stealing current session state does not decrypt earlier messages
- No sender identity key or address appears in clear in any memo
- Receipts and reactions are indistinguishable from text messages on the wire
- Identity-key substitution in a prekey bundle is caught
- PIN vault: unlock, duress, panic and wrong PINs; identical file size; the duress PIN never wipes; the panic PIN wipes only the real profile; version 1 vaults still open
- Deleting a chat erases its keys and nothing brings it back; ending a chat tells the contact once, and only the contact can end it
- An ML-KEM key that is not in canonical form is refused, also inside an invite its owner signed

## Measured sizes
- Single-memo text: up to 402 bytes (512 minus 25 envelope, 68 encrypted header, 16 tag, 1 kind byte)
- Handshake (INIT plus first message): 4 memos in one transaction
- PIN vault file: 3,176 bytes (version 1: 2,124). One Argon2id run per unlock attempt: about 0.1 s on this machine (64 MiB)

## Design decisions (v0.2, plus the v0.3 memo marker)
1. **AEAD fixed:** ChaCha20-Poly1305.
2. **Envelope:** added a 2-byte `body_len` at offset 22 so random padding can be stripped; chunk index and total are 1 byte each. Header is 24 bytes; max body 488.
3. **Safety number:** SHA-512 (not SHA-256), so 60 digits come from 60 bytes.
4. **Identity binding:** the signed-prekey signature now also covers the X25519 identity key, and the initiator sends a binding signature. Blocks an attacker pairing your signing key with their own DH key.
5. **Initiator identity encrypted:** INIT hides Alice's identity keys and address under a key from DH(EK, SPK) plus the KEM secret. Someone holding only Bob's viewing key can't see who is contacting him.
6. **All post-handshake traffic is type MSG:** the real kind (text, receipt, reaction, close) is inside the encryption.
7. **conv_tag epoch:** one day; receivers accept yesterday, today and tomorrow.
8. **Duress wipe:** the app can't know which slot is real, so the wipe instruction is stored encrypted inside the slot that triggers it. Since vault version 2 that is a separate panic PIN, which records the real slot's index; the duress PIN itself never wipes.
9. **v0.3: ZIP-302 marker.** Every memo starts with `0xFF`, which ZIP-302 defines as arbitrary binary data. Wallets read any first byte of `0xF4` or below as UTF-8 text, so v0.2 memos (starting "ZW") were rejected by the Zcash SDK. The header is now 25 bytes and the envelope version is 2.

## Known limits
- Python can't zeroize memory. The Rust core wipes message keys, chain keys and vault keys
  after use.
- Argon2id parameters should be tuned on a real iPhone (target about 0.5 s).
- One device per profile, and chats between two people: nothing else is in the protocol.
- Zcash plumbing (building the shielded transaction, reading memos) is the wallet's job.
  This code only produces and consumes 512-byte memos.

## Implementations
- `../zkw-core` (Rust) matches every value in `vectors/test_vectors.json` and passes the
  ported end-to-end tests.
- `../zkw-ffi` exposes the Rust core to Swift for the iOS app.
