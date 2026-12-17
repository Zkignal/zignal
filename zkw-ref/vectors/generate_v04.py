"""Test vectors for build 8's protocol, made by the reference model (`zkw/v04.py`).
Run from this folder's parent:  python3 -m vectors.generate_v04

Writes three files into `../zkw-core/tests/`, which the Rust core must reproduce byte for byte:
`v04_vectors.json` (the building blocks), `v04_invite_vectors.json` (identity, invite, key
schedule of the first exchange) and `v04_ratchet_vectors.json` (the ratchet's key derivation).

Inputs come from fixed generators, so every run writes the same files, with one exception: the
ML-KEM ciphertexts in `v04_vectors.json` are made with fresh randomness by the library (the Rust
tests open each one with the key beside it, so any run's file is a valid test).
Regenerate only after a deliberate protocol change.
"""
import json
import os
import random
import struct  # noqa: F401  (used by the vector builders below)
import sys     # noqa: F401

from cryptography.hazmat.primitives import serialization as ser  # noqa: F401
from cryptography.hazmat.primitives.asymmetric import ec  # noqa: F401
from cryptography.hazmat.primitives.asymmetric.mlkem import (MLKEM768PrivateKey, MLKEM768PublicKey,  # noqa: F401
                                                              MLKEM1024PrivateKey, MLKEM1024PublicKey)

from zkw import v04 as m

# The builders below are written as flat scripts on purpose: each value is made right where it
# is stored, in the order the Rust tests read it.
# flake8: noqa: E701, E702, E731


def primitives() -> dict:
    r = random.Random(20261214)
    rb = lambda n: bytes(r.getrandbits(8) for _ in range(n))
    hx = lambda b: None if b is None else bytes(b).hex()
    out = {"note": "Written by the build 8 Python model (zkw-ref/zkw/v04.py). Do not edit by hand."}

    out["hkdf"] = []
    for i in range(10):
        ikm, salt, info, n = rb(r.randrange(1, 90)), (None if i % 3 == 0 else rb(r.randrange(0, 70))), rb(r.randrange(0, 48)), r.choice([32, 64, 66, 96, 200])
        out["hkdf"].append({"ikm": hx(ikm), "salt": hx(salt), "info": hx(info), "len": n, "okm": hx(m.hkdf(ikm, salt=salt, info=info, length=n))})
    out["hmac32"] = [{"key": hx(k), "data": hx(d), "mac": hx(m.hmac32(k, d))} for k, d in ((rb(r.randrange(1, 150)), rb(r.randrange(0, 300))) for _ in range(6))]
    out["sha512"] = []
    for _ in range(5):
        parts = [rb(r.randrange(0, 120)) for _ in range(r.randrange(0, 5))]
        out["sha512"].append({"parts": [hx(p) for p in parts], "hash": hx(m.sha512(*parts))})
    out["lp"] = [{"b": hx(b), "out": hx(m.lp(b))} for b in (b"", rb(1), rb(67), rb(1568))]

    keys = []
    for i in range(12):
        seed, label = rb(r.choice([32, 64])), (m.L_IDENTITY if i % 2 == 0 else rb(r.randrange(1, 30)))
        priv = m.p521_from_seed(seed, label)
        keys.append(priv)
        out.setdefault("p521", []).append({"seed": hx(seed), "label": hx(label), "priv": hx(priv), "pub": hx(m.p521_pub(priv))})
    out["dh"] = []
    for i in range(0, 12, 2):
        a, b = keys[i], keys[i + 1]
        ss = m.dh(a, m.p521_pub(b)); assert ss == m.dh(b, m.p521_pub(a))
        out["dh"].append({"a_priv": hx(a), "a_pub": hx(m.p521_pub(a)), "b_priv": hx(b), "b_pub": hx(m.p521_pub(b)), "ss": hx(ss)})

    # public keys the model refuses; the Rust core must refuse every one of them too
    good = m.p521_pub(keys[0]); k0 = ec.derive_private_key(int.from_bytes(keys[0], "big"), ec.SECP521R1())
    unc = k0.public_key().public_bytes(ser.Encoding.X962, ser.PublicFormat.UncompressedPoint)
    P = (1 << 521) - 1; nums = k0.public_key().public_numbers(); B = (nums.y * nums.y - nums.x ** 3 + 3 * nums.x) % P
    x = 5
    while pow((x ** 3 - 3 * x + B) % P, (P - 1) // 2, P) == 1: x += 1
    bad = {"uncompressed (04)": unc, "compact (05)": b"\x05" + good[1:], "hybrid (06)": b"\x06" + unc[1:], "tag 00": b"\x00" + good[1:],
           "identity": b"\x00", "empty": b"", "one byte short": good[:-1], "one byte long": good + b"\x00",
           "not on the curve": b"\x02" + x.to_bytes(66, "big"), "x at the field prime": b"\x02" + P.to_bytes(66, "big"),
           "x above the field prime": b"\x03" + (P + 7).to_bytes(66, "big"), "x of all ones": b"\x02" + b"\xff" * 66}
    for name, b_ in bad.items():
        try: m.p521_check(b_); raise SystemExit(f"the model accepts: {name}")
        except m.CryptoError: pass
    out["p521_bad_pub"] = [{"what": k, "pub": hx(v)} for k, v in bad.items()]
    out["p521_bad_priv"] = [{"what": "zero", "priv": "00" * 66}, {"what": "all ones (above the order)", "priv": "01" + "ff" * 65},
                            {"what": "too many bits", "priv": "ff" * 66}, {"what": "short", "priv": "00" * 65}, {"what": "long", "priv": "00" * 67}]
    for c in out["p521_bad_priv"]:
        try: m.p521_pub(bytes.fromhex(c["priv"])); raise SystemExit("the model accepts a bad private key: " + c["what"])
        except m.CryptoError: pass

    def kem_cases(Priv, Pub, n):
        cases = []
        for i in range(n):
            seed = rb(64); sk = Priv.from_seed_bytes(seed); ek = sk.public_key().public_bytes_raw()
            ss, ct = Pub.from_public_bytes(ek).encapsulate()
            badct = bytearray(ct); badct[r.randrange(len(ct))] ^= 1 << r.randrange(8); badct = bytes(badct)
            cases.append({"seed": hx(seed), "ek": hx(ek), "ct": hx(ct), "ss": hx(ss), "bad_ct": hx(badct), "bad_ss": hx(sk.decapsulate(badct))})
        return cases
    out["kem1024"] = kem_cases(MLKEM1024PrivateKey, MLKEM1024PublicKey, 6)
    out["kem768"] = kem_cases(MLKEM768PrivateKey, MLKEM768PublicKey, 6)
    for c in out["kem1024"]: assert m.kem_ek_ok(bytes.fromhex(c["ek"])) and m.kem_decaps(bytes.fromhex(c["seed"]), bytes.fromhex(c["ct"])) == bytes.fromhex(c["ss"])
    def spoil(ek, pos):
        e = bytearray(ek); e[pos - pos % 3] = 0xFF; e[pos - pos % 3 + 1] |= 0x0F; return bytes(e)
    for size, key in (("kem1024_bad_ek", "kem1024"), ("kem768_bad_ek", "kem768")):
        ek = bytes.fromhex(out[key][0]["ek"]); body = len(ek) - 32
        out[size] = [hx(spoil(ek, p)) for p in (0, 3, body // 2, body - 3)] + [hx(ek[:-1]), hx(ek + b"\x00")]
    for e in out["kem1024_bad_ek"]: assert not m.kem_ek_ok(bytes.fromhex(e))
    return out


def invite() -> dict:
    r = random.Random(2026121501)
    rb = lambda n: bytes(r.getrandbits(8) for _ in range(n))
    hx = lambda b: bytes(b).hex()
    out = {"note": "Written by the build 8 Python model (zkw-ref/zkw/v04.py). Do not edit by hand."}

    out["identity"] = []
    for n in (32, 64, 33, 48):
        seed = rb(n); i = m.Identity.from_seed(seed)
        out["identity"].append({"seed": hx(seed), "pub": hx(i.pub)})
    for n in (0, 16, 31):
        try: m.Identity.from_seed(rb(n)); raise SystemExit("the model accepts a short seed")
        except m.CryptoError: pass
    out["identity_short_seed_lengths"] = [0, 16, 31]

    def invite(alen):
        ik = m.p521_pub(m.p521_from_seed(rb(32), b"vec-ik")); otk = m.p521_pub(m.p521_from_seed(rb(32), b"vec-otk"))
        ek = MLKEM1024PrivateKey.from_seed_bytes(rb(64)).public_key().public_bytes_raw()
        return m.Invite(rb(alen), ik, otk, ek, rb(32), r.randrange(1, 2**40), rb(16))
    out["invite"] = []
    for alen in (106, 1, 78, 256, 141):
        inv = invite(alen); b = inv.to_bytes(); back = m.Invite.from_bytes(b); assert back == inv and len(b) == m.INVITE_FIXED + alen
        out["invite"].append({"address": hx(inv.address), "ik": hx(inv.ik), "otk": hx(inv.otk), "pq_ek": hx(inv.pq_ek), "secret": hx(inv.secret),
                              "expiry": inv.expiry, "invite_id": hx(inv.invite_id), "bytes": hx(b)})
    good = invite(106); g = good.to_bytes(); a0 = 6 + 106
    def with_field(off, data): return g[:off] + data + g[off + len(data):]
    unc = b"\x04" + good.ik[1:]                       # wrong first byte on a real x
    spoiled = bytearray(good.pq_ek); spoiled[0] = 0xFF; spoiled[1] |= 0x0F
    bad = {
        "empty": b"", "five bytes": g[:5], "wrong magic": b"ZWI1" + g[4:], "old magic": b"ZWI\x00" + g[4:],
        "one byte short": g[:-1], "one byte long": g + b"\x00",
        "address length zero": m.INVITE_MAGIC + struct.pack(">H", 0) + g[a0:],
        "address length 257": m.INVITE_MAGIC + struct.pack(">H", 257) + rb(257) + g[a0:],
        "address length says more than is there": m.INVITE_MAGIC + struct.pack(">H", 107) + g[6:],
        "identity key with first byte 04": with_field(a0, unc),
        "identity key with first byte 05": with_field(a0, b"\x05" + good.ik[1:]),
        "identity key not on the curve": with_field(a0, b"\x02" + b"\xff" * 66),
        "one-time key with first byte 00": with_field(a0 + 67, b"\x00" + good.otk[1:]),
        "one-time key all zero": with_field(a0 + 67, bytes(67)),
        "ML-KEM key with an out-of-range number": with_field(a0 + 134, bytes(spoiled)),
    }
    for name, b in bad.items():
        try: m.Invite.from_bytes(b); raise SystemExit("the model accepts: " + name)
        except m.CryptoError: pass
    out["invite_bad"] = [{"what": k, "bytes": hx(v)} for k, v in bad.items()]

    out["th0"] = []; out["th"] = []; out["id_key"] = []; out["handshake_kdf"] = []; out["ad"] = []; out["safety"] = []; out["conv_tag"] = []
    for _ in range(4):
        inv_b, head, enc = rb(r.randrange(1, 2100)), rb(m.INIT_HEAD), rb(r.randrange(20, 400))
        out["th0"].append({"invite": hx(inv_b), "head": hx(head), "out": hx(m._th0(inv_b, head))})
        out["th"].append({"invite": hx(inv_b), "head": hx(head), "enc_id": hx(enc), "out": hx(m._th(inv_b, head, enc))})
        dh1, dh2, dh3, ss, secret, th = rb(66), rb(66), rb(66), rb(32), rb(32), rb(64)
        k, n = m._id_key(dh3, ss, secret, th)
        out["id_key"].append({"dh3": hx(dh3), "ss": hx(ss), "secret": hx(secret), "th0": hx(th), "key": hx(k), "nonce": hx(n)})
        sk, hka, nhkb, ck = m.handshake_kdf(dh1, dh2, dh3, ss, secret, th)
        out["handshake_kdf"].append({"dh1": hx(dh1), "dh2": hx(dh2), "dh3": hx(dh3), "ss": hx(ss), "secret": hx(secret), "th": hx(th),
                                     "sk": hx(sk), "hka": hx(hka), "nhkb": hx(nhkb), "conv_key": hx(ck)})
        iki, ikr, ai, ar = rb(67), rb(67), rb(r.randrange(1, 257)), rb(r.randrange(1, 257))
        out["ad"].append({"th": hx(th), "ik_init": hx(iki), "ik_resp": hx(ikr), "addr_init": hx(ai), "addr_resp": hx(ar), "out": hx(m._ad(th, iki, ikr, ai, ar))})
        out["safety"].append({"th": hx(th), "number": m.safety_number(th)})
        ckey, epoch = rb(32), r.choice([0, 1, 20437, 2**32 - 1])
        out["conv_tag"].append({"conv_key": hx(ckey), "epoch": epoch, "tag": hx(m.conv_tag(ckey, epoch))})
    out["constants"] = {"INVITE_FIXED": m.INVITE_FIXED, "ADDR_FIELD": m.ADDR_FIELD, "ID_PT_LEN": m.ID_PT_LEN, "INIT_HEAD": m.INIT_HEAD,
                        "INVITE_LIFE_S": m.INVITE_LIFE_S, "INVITE_SEND_MARGIN_S": m.INVITE_SEND_MARGIN_S, "ENV_VERSION": m.ENV_VERSION}
    return out


def ratchet() -> dict:
    r = random.Random(2026121502); rb = lambda n: bytes(r.getrandbits(8) for _ in range(n)); hx = lambda b: bytes(b).hex()
    out = {"note": "Written by the build 8 Python model (zkw-ref/zkw/v04.py). Do not edit by hand.",
           "constants": {"ENC_HEADER_LEN": m.ENC_HEADER_LEN, "HEADER_PT_LEN": m.HEADER_PT_LEN, "ITEM_HEAD": m.ITEM_HEAD, "MIN_CHUNK": m.MIN_CHUNK,
                         "MAX_SKIP": m.MAX_SKIP, "MAX_STORED_SKIPPED": m.MAX_STORED_SKIPPED, "SKIP_TTL_S": m.SKIP_TTL_S, "MAX_BODY": m.MAX_BODY},
           "kdf_rk": [], "kdf_ck": [], "msg_keys": []}
    for n in (0, 1, 2, 3, 0, 2):
        rk, dh_out, secrets = rb(32), rb(66), [rb(32) for _ in range(n)]
        a, b, c = m.kdf_rk(rk, dh_out, secrets)
        out["kdf_rk"].append({"rk": hx(rk), "dh": hx(dh_out), "secrets": [hx(s) for s in secrets], "rk2": hx(a), "ck": hx(b), "nhk": hx(c)})
    for _ in range(4):
        ck = rb(32); a, b = m.kdf_ck(ck); out["kdf_ck"].append({"ck": hx(ck), "next": hx(a), "mk": hx(b)})
        mk = rb(32); k, n = m._msg_keys(mk); out["msg_keys"].append({"mk": hx(mk), "key": hx(k), "nonce": hx(n)})
    return out


FILES = (("v04_vectors.json", primitives), ("v04_invite_vectors.json", invite), ("v04_ratchet_vectors.json", ratchet))

if __name__ == "__main__":
    tests = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "zkw-core", "tests")
    for name, build in FILES:
        with open(os.path.join(tests, name), "w", encoding="utf-8") as fh:
            json.dump(build(), fh, indent=1)
        print("written:", name)
