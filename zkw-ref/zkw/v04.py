"""Reference model of the build 8 protocol (memo envelope version 3).

A Python model of what build 8 speaks: the invite, the first exchange (P-521 + ML-KEM-1024 +
invite secret, with the whole handshake hashed in), the P-521 Double Ratchet with encrypted
headers, and the post-quantum renewal carried in spare memo space. It models the protocol only.
The Rust core (`zkw-core/src/v04`) is checked against it with the vectors made by
`vectors/generate_v04.py`. It has had no outside review.

Kept from the protocol of builds 1 to 7 (the other files in this folder): the 512-byte memo
envelope, chunking, the daily conversation tag, ChaCha20-Poly1305, MAX_SKIP = 200.

Choices made for build 8: SHA-512 for HKDF, HMAC and the handshake hash; no grace after an invite
ends, and the sender stops an hour before the end; a second chat with the same contact is kept
7 days; there is no cold-contact flow (HELLO and BUNDLE memos are not read).

Needs Python 3.11+ and `cryptography` >= 50 (P-521 and ML-KEM-1024). Nothing else.
"""
from __future__ import annotations

import hashlib
import hmac as _hmac
import json
import os
import struct
from collections import OrderedDict
from dataclasses import dataclass, field

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.mlkem import MLKEM1024PrivateKey, MLKEM1024PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

# ---------------- constants ----------------
DAY = 86_400
INVITE_LIFE_S = 7 * DAY        # no grace after the end
INVITE_SEND_MARGIN_S = 3600    # the sender stops using an invite an hour before it ends.
                               # A transaction expires after 120 blocks (about 50 minutes), so a first
                               # message is either mined before the invite ends or never mined.
SKIP_TTL_S = 14 * DAY          # a key kept for a message that has not arrived yet
SPARE_SESSION_TTL_S = 7 * DAY  # a second chat with the same contact, unused this long, goes
MAX_SKIP = 200
MAX_STORED_SKIPPED = 200
MAX_SESSIONS_PER_CONTACT = 2
SEEN_TTL_S = 30 * DAY
EPOCH_S = DAY
MIN_CHUNK = 32                 # smallest key piece worth sending in spare space

P521_PUB = 67                  # compressed point
P521_PRIV = 66
P521_SS = 66
KEM_EK = 1568
KEM_CT = 1568
KEM_SEED = 64
TAG = 16
NONCE = 12

L_IDENTITY = b"zkw/identity/v2"
L_TH0 = b"zkw/th0/v2"
L_TH = b"zkw/th/v2"
L_INIT_ID = b"zkw/init-identity/v2"
L_HS = b"zkw/handshake/v2"
L_AD = b"zkw/ad/v2"
L_RK = b"zkw/ratchet/rk/v2"
L_MSG = b"zkw/ratchet/msg/v2"
L_HDR = b"zkw/hdr/v2"
L_CONVTAG = b"zkw/convtag/v1"
L_SAFETY = b"zkw/safety/v2"

CURVE = ec.SECP521R1()


class CryptoError(Exception):
    """Any validation or authentication failure. Never tell the sender which."""


# ---------------- primitives ----------------
def rand(n: int) -> bytes:
    return os.urandom(n)


def hkdf(ikm: bytes, *, salt: bytes | None, info: bytes, length: int) -> bytes:
    return HKDF(algorithm=hashes.SHA512(), length=length, salt=salt, info=info).derive(ikm)


def hmac32(key: bytes, data: bytes) -> bytes:
    """HMAC-SHA-512, first 32 bytes."""
    return _hmac.new(key, data, hashlib.sha512).digest()[:32]


def sha512(*parts: bytes) -> bytes:
    h = hashlib.sha512()
    for p in parts:
        h.update(p)
    return h.digest()


def lp(b: bytes) -> bytes:
    return struct.pack(">I", len(b)) + b


def _load_priv(priv: bytes):
    if len(priv) != P521_PRIV:
        raise CryptoError("bad private key length")
    try:
        return ec.derive_private_key(int.from_bytes(priv, "big"), CURVE)
    except ValueError as e:
        raise CryptoError("bad private key") from e


def p521_gen() -> bytes:
    k = ec.generate_private_key(CURVE)
    return k.private_numbers().private_value.to_bytes(P521_PRIV, "big")


def p521_pub(priv: bytes) -> bytes:
    return _load_priv(priv).public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.CompressedPoint)


def p521_check(pub: bytes):
    """Only a compressed point on the curve is accepted (not the identity, not uncompressed)."""
    if not isinstance(pub, (bytes, bytearray)) or len(pub) != P521_PUB or pub[0] not in (2, 3):
        raise CryptoError("bad public key")
    try:
        return ec.EllipticCurvePublicKey.from_encoded_point(CURVE, bytes(pub))
    except ValueError as e:
        raise CryptoError("bad public key") from e


def dh(priv: bytes, pub: bytes) -> bytes:
    out = _load_priv(priv).exchange(ec.ECDH(), p521_check(pub))
    if len(out) != P521_SS or out == bytes(P521_SS):
        raise CryptoError("bad DH output")
    return out


def p521_from_seed(seed: bytes, label: bytes) -> bytes:
    """Deterministic key from a seed (rejection sampling; no curve constant typed by hand)."""
    for ctr in range(256):
        cand = bytearray(hkdf(seed, salt=b"zkw", info=label + bytes([ctr]), length=P521_PRIV))
        cand[0] &= 0x01  # 521 bits
        try:
            ec.derive_private_key(int.from_bytes(cand, "big"), CURVE)
            return bytes(cand)
        except ValueError:
            continue
    raise CryptoError("no key from seed")


def kem_gen() -> tuple[bytes, bytes]:
    """Returns (seed, encapsulation key). Only the 64-byte seed is stored."""
    seed = rand(KEM_SEED)
    return seed, MLKEM1024PrivateKey.from_seed_bytes(seed).public_key().public_bytes_raw()


def kem_ek_ok(ek: bytes) -> bool:
    """FIPS 203 section 7.2 modulus check: every 12-bit coefficient must be below q = 3329."""
    if len(ek) != KEM_EK:
        return False
    body = ek[:KEM_EK - 32]
    for i in range(0, len(body), 3):
        a = body[i] | ((body[i + 1] & 0x0F) << 8)
        b = (body[i + 1] >> 4) | (body[i + 2] << 4)
        if a >= 3329 or b >= 3329:
            return False
    return True


def kem_encaps(ek: bytes) -> tuple[bytes, bytes]:
    if not kem_ek_ok(ek):
        raise CryptoError("bad ML-KEM key")
    try:
        ss, ct = MLKEM1024PublicKey.from_public_bytes(ek).encapsulate()
    except ValueError as e:
        raise CryptoError("bad ML-KEM key") from e
    return ct, ss


def kem_decaps(seed: bytes, ct: bytes) -> bytes:
    if len(ct) != KEM_CT:
        raise CryptoError("bad ML-KEM ciphertext length")
    return MLKEM1024PrivateKey.from_seed_bytes(seed).decapsulate(ct)


def aead_seal(key: bytes, nonce: bytes, pt: bytes, ad: bytes) -> bytes:
    return ChaCha20Poly1305(key).encrypt(nonce, pt, ad)


def aead_open(key: bytes, nonce: bytes, ct: bytes, ad: bytes) -> bytes:
    if len(ct) < TAG:
        raise CryptoError("too short")
    try:
        return ChaCha20Poly1305(key).decrypt(nonce, ct, ad)
    except InvalidTag as e:
        raise CryptoError("authentication failed") from e


# ---------------- memo envelope (unchanged layout; version byte 3) ----------------
MEMO_LEN = 512
HEADER_LEN = 25
MAX_BODY = MEMO_LEN - HEADER_LEN  # 487
MAX_CHUNKS = 15
ENV_VERSION = 3
T_INIT, T_MSG = 0x03, 0x10


@dataclass(frozen=True)
class Envelope:
    type: int
    conv_tag: bytes
    chunk_index: int
    chunk_total: int
    msg_id: bytes
    body: bytes

    def encode(self) -> bytes:
        head = (b"\xffZW" + bytes([ENV_VERSION, self.type]) + self.conv_tag
                + bytes([self.chunk_index, self.chunk_total]) + self.msg_id + struct.pack(">H", len(self.body)))
        return head + self.body + rand(MEMO_LEN - HEADER_LEN - len(self.body))

    @classmethod
    def decode(cls, memo: bytes) -> "Envelope | None":
        if len(memo) != MEMO_LEN or memo[:3] != b"\xffZW" or memo[3] != ENV_VERSION:
            return None
        t, idx, total = memo[4], memo[13], memo[14]
        blen = struct.unpack(">H", memo[23:25])[0]
        if t not in (T_INIT, T_MSG) or blen > MAX_BODY or not (1 <= total <= MAX_CHUNKS and idx < total):
            return None
        return cls(t, memo[5:13], idx, total, memo[15:23], memo[HEADER_LEN:HEADER_LEN + blen])


def split(type_: int, conv_tag: bytes, payload: bytes) -> list[bytes]:
    msg_id = rand(8)
    parts = [payload[i:i + MAX_BODY] for i in range(0, len(payload), MAX_BODY)] or [b""]
    if len(parts) > MAX_CHUNKS:
        raise CryptoError("payload needs too many memos")
    return [Envelope(type_, conv_tag, i, len(parts), msg_id, p).encode() for i, p in enumerate(parts)]


class Reassembler:
    def __init__(self, ttl_s: int = 3600, max_pending: int = 64):
        self._p: dict[bytes, list] = {}
        self._ttl, self._max = ttl_s, max_pending

    def add(self, env: Envelope, now: float):
        for k in [k for k, v in self._p.items() if now - v[0] > self._ttl]:
            del self._p[k]
        if env.chunk_total == 1:
            return env.type, env.conv_tag, env.msg_id, env.body
        e = self._p.get(env.msg_id)
        if e is None:
            if len(self._p) >= self._max:
                del self._p[min(self._p, key=lambda k: self._p[k][0])]
            e = self._p[env.msg_id] = [now, env.type, env.chunk_total, env.conv_tag, {}]
        if (e[1], e[2], e[3]) != (env.type, env.chunk_total, env.conv_tag):
            return None
        e[4][env.chunk_index] = env.body
        if len(e[4]) == e[2]:
            del self._p[env.msg_id]
            return e[1], e[3], env.msg_id, b"".join(e[4][i] for i in range(e[2]))
        return None


# ---------------- ratchet with post-quantum renewal ----------------
HEADER_PT_LEN = P521_PUB + 4 + 4 + 4          # ratchet key, pn, n, applied count
ENC_HEADER_LEN = NONCE + HEADER_PT_LEN + TAG  # 107
I_EK, I_CT = 1, 2                              # "a piece of my key" / "a piece of my answer to your key"
ITEM_HEAD = 1 + 4 + 2 + 2                      # kind, round, offset, length
MAX_WAITING_SECRETS = 16                       # renewal secrets waiting on each side; more key pieces are ignored


def kdf_rk(rk: bytes, dh_out: bytes, secrets: list[bytes]) -> tuple[bytes, bytes, bytes]:
    okm = hkdf(dh_out + b"".join(secrets), salt=rk, info=L_RK + bytes([len(secrets)]), length=96)
    return okm[:32], okm[32:64], okm[64:]


def kdf_ck(ck: bytes) -> tuple[bytes, bytes]:
    return hmac32(ck, b"\x02"), hmac32(ck, b"\x01")


def _msg_keys(mk: bytes) -> tuple[bytes, bytes]:
    okm = hkdf(mk, salt=None, info=L_MSG, length=44)
    return okm[:32], okm[32:]


class Asm:
    """Collects one 1,568-byte object from pieces. A piece that contradicts bytes already held is ignored."""

    def __init__(self, buf: bytes | None = None, have: bytes | None = None):
        self.buf = bytearray(buf if buf is not None else KEM_EK)
        self.have = bytearray(have if have is not None else KEM_EK)

    def put(self, off: int, data: bytes) -> bool:
        if not data or off + len(data) > KEM_EK:
            return False
        for i, b in enumerate(data):
            if self.have[off + i] and self.buf[off + i] != b:
                return False
        self.buf[off:off + len(data)] = data
        self.have[off:off + len(data)] = b"\x01" * len(data)
        return True

    def full(self) -> bool:
        return all(self.have)

    def copy(self) -> "Asm":
        return Asm(bytes(self.buf), bytes(self.have))


class Ratchet:
    """P-521 Double Ratchet with encrypted headers, plus two renewal lanes.

    "My lane": I make an ML-KEM-1024 key and send it in pieces; the other side answers with a
    ciphertext in pieces; I learn the secret last, mix it into my next sending chain and say so
    in that chain's (encrypted) headers. "Their lane" is the same with the roles swapped.
    Every state field is bytes or a number, so a copy is exact and a failed message changes nothing.
    """

    def __init__(self, pq: bool = True):
        self.pq = pq
        self.keygen = p521_gen
        self.dhs = self.dhr = None
        self.rk = b""
        self.cks = self.ckr = self.hks = self.hkr = self.nhks = self.nhkr = None
        self.ns = self.nr = self.pn = 0
        self.skipped: "OrderedDict[tuple[bytes, int], tuple[bytes, float]]" = OrderedDict()
        # my lane
        self.my_round = 0
        self.my_seed = self.my_ek = None
        self.my_cur = 0
        self.my_sent = 0              # bytes of my key sent at least once
        self.my_acked = False
        self.my_ct = Asm()
        self.my_ready: dict[int, bytes] = {}
        self.my_applied = 0
        self.send_applied = 0
        # their lane
        self.th_round = 0
        self.th_ek = Asm()
        self.th_ct = None
        self.th_cur = 0
        self.th_sent = 0              # bytes of my answer sent at least once
        self.resend_turn = 0
        self.th_pending: dict[int, bytes] = {}
        self.th_applied = 0
        self.mixes = 0  # count of secrets mixed (both lanes), for the tests

    # ---- start ----
    @classmethod
    def init_initiator(cls, sk: bytes, peer_dh_pub: bytes, hka: bytes, nhkb: bytes, pq=True, keygen=p521_gen):
        s = cls(pq)
        s.keygen = keygen
        s.dhs = keygen()
        s.dhr = peer_dh_pub
        s.rk, s.cks, s.nhks = kdf_rk(sk, dh(s.dhs, s.dhr), [])
        s.hks, s.nhkr = hka, nhkb
        s._new_my_round(0)
        return s

    @classmethod
    def init_responder(cls, sk: bytes, my_dh_priv: bytes, hka: bytes, nhkb: bytes, pq=True, keygen=p521_gen):
        s = cls(pq)
        s.keygen = keygen
        s.dhs, s.rk, s.nhks, s.nhkr = my_dh_priv, sk, nhkb, hka
        s._new_my_round(0)
        return s

    def _new_my_round(self, rnd: int) -> None:
        self.my_round, self.my_cur, self.my_sent, self.my_acked, self.my_ct = rnd, 0, 0, False, Asm()
        if self.pq:
            self.my_seed, self.my_ek = kem_gen()

    # ---- send ----
    def _unsent(self, kind: int):
        """Bytes of this object not yet sent once, or None if there is nothing of this kind to send."""
        if kind == I_CT:
            return None if self.th_ct is None else KEM_CT - self.th_sent
        return None if (self.my_acked or self.my_ek is None) else KEM_EK - self.my_sent

    def _order(self) -> list[int]:
        """What to put in spare space, first to last: whatever is closest to being fully sent once;
        after that, repeats (in case a message was never mined), taking turns."""
        have = [(self._unsent(k), k) for k in (I_CT, I_EK) if self._unsent(k) is not None]
        fresh = [k for u, k in sorted(have) if u > 0]
        again = [k for u, k in have if u == 0]
        if len(again) == 2 and self.resend_turn:
            again.reverse()
        return fresh + again

    def _take(self, kind: int, budget: int):
        if self._unsent(kind) is None:
            return None
        src, rnd, cur = (self.th_ct, self.th_round, self.th_cur) if kind == I_CT else (self.my_ek, self.my_round, self.my_cur)
        if budget - ITEM_HEAD < MIN_CHUNK:
            return None
        off, n = cur, min(budget - ITEM_HEAD, len(src) - cur)
        nxt = (off + n) % len(src)
        if kind == I_CT:
            if self.th_sent >= KEM_CT:
                self.resend_turn ^= 1
            self.th_cur, self.th_sent = nxt, min(KEM_CT, self.th_sent + n)
        else:
            if self.my_sent >= KEM_EK:
                self.resend_turn ^= 1
            self.my_cur, self.my_sent = nxt, min(KEM_EK, self.my_sent + n)
        return bytes([kind]) + struct.pack(">IHH", rnd, off, n) + src[off:off + n]

    def encrypt(self, kind: int, data: bytes, ad: bytes, prefix: int = 0) -> bytes:
        """prefix: bytes that travel in front of this message in the same memos (the first message only)."""
        if self.cks is None or self.hks is None:
            raise CryptoError("cannot send before receiving the first message")
        base = prefix + ENC_HEADER_LEN + TAG + 2 + len(data)
        budget = -base % MAX_BODY if base % MAX_BODY else 0
        items = []
        if self.pq:
            for k in self._order():
                it = self._take(k, budget)
                if it is not None:
                    items.append(it)
                    budget -= len(it)
        pt = bytes([kind, len(items)]) + b"".join(items) + data
        self.cks, mk = kdf_ck(self.cks)
        nonce = rand(NONCE)
        hdr = nonce + aead_seal(self.hks, nonce,
                                p521_pub(self.dhs) + struct.pack(">III", self.pn, self.ns, self.send_applied), L_HDR)
        self.ns += 1
        key, n2 = _msg_keys(mk)
        return hdr + aead_seal(key, n2, pt, ad + hdr)

    # ---- receive (all or nothing) ----
    def decrypt(self, wire: bytes, ad: bytes, now: float) -> tuple[int, bytes]:
        if len(wire) < ENC_HEADER_LEN + TAG + 2:
            raise CryptoError("message too short")
        work = self.copy()
        out = work._decrypt(wire[:ENC_HEADER_LEN], wire[ENC_HEADER_LEN:], ad, now)
        self.__dict__.update(work.__dict__)
        return out

    @staticmethod
    def _hdr(hk, enc):
        if hk is None:
            return None
        try:
            pt = aead_open(hk, enc[:NONCE], enc[NONCE:], L_HDR)
        except CryptoError:
            return None
        pn, n, applied = struct.unpack(">III", pt[P521_PUB:])
        return pt[:P521_PUB], pn, n, applied

    def purge(self, now: float) -> None:
        """Erase skipped-message keys older than 14 days of chain time. Run on every sync as well."""
        for k in [k for k, v in self.skipped.items() if now - v[1] > SKIP_TTL_S]:
            del self.skipped[k]

    def _decrypt(self, enc_header: bytes, ct: bytes, ad: bytes, now: float) -> tuple[int, bytes]:
        self.purge(now)
        full_ad = ad + enc_header
        for (hk, n), (mk, _) in list(self.skipped.items()):
            h = self._hdr(hk, enc_header)
            if h is not None and h[2] == n:
                key, n2 = _msg_keys(mk)
                pt = aead_open(key, n2, ct, full_ad)
                del self.skipped[(hk, n)]
                return self._plain(pt)
        h = self._hdr(self.hkr, enc_header)
        step = False
        if h is None:
            h = self._hdr(self.nhkr, enc_header)
            step = h is not None
        if h is None:
            raise CryptoError("header did not decrypt")
        dh_pub, pn, n, applied = h
        if step:
            self._skip(pn, now)
            self._dh_ratchet(dh_pub, applied)
        elif applied != self.th_applied:
            raise CryptoError("applied count changed inside a chain")
        self._skip(n, now)
        self.ckr, mk = kdf_ck(self.ckr)
        self.nr += 1
        key, n2 = _msg_keys(mk)
        return self._plain(aead_open(key, n2, ct, full_ad))

    def _skip(self, until: int, now: float) -> None:
        if until < self.nr:
            raise CryptoError("replayed or duplicate message")
        if until - self.nr > MAX_SKIP:
            raise CryptoError("too many skipped messages")
        if self.ckr is None:
            return
        while self.nr < until:
            self.ckr, mk = kdf_ck(self.ckr)
            self.skipped[(self.hkr, self.nr)] = (mk, now)
            self.nr += 1
            while len(self.skipped) > MAX_STORED_SKIPPED:
                self.skipped.popitem(last=False)

    def _dh_ratchet(self, dh_pub: bytes, applied: int) -> None:
        p521_check(dh_pub)
        if applied < self.th_applied:
            raise CryptoError("applied count went back")
        need = list(range(self.th_applied, applied))
        if any(i not in self.th_pending for i in need):
            raise CryptoError("secret announced that we do not hold")
        theirs = [self.th_pending.pop(i) for i in need]
        self.th_applied = applied
        self.pn, self.ns, self.nr = self.ns, 0, 0
        self.hks, self.hkr, self.dhr = self.nhks, self.nhkr, dh_pub
        self.rk, self.ckr, self.nhkr = kdf_rk(self.rk, dh(self.dhs, self.dhr), theirs)
        self.dhs = self.keygen()
        mine = [self.my_ready.pop(i) for i in sorted(self.my_ready)]
        self.my_applied += len(mine)
        self.send_applied = self.my_applied
        self.rk, self.cks, self.nhks = kdf_rk(self.rk, dh(self.dhs, self.dhr), mine)
        self.mixes += len(theirs) + len(mine)

    def _plain(self, pt: bytes) -> tuple[int, bytes]:
        if len(pt) < 2:
            raise CryptoError("empty plaintext")
        kind, count, o = pt[0], pt[1], 2
        if count > 2:
            raise CryptoError("too many key pieces")
        items = []
        for _ in range(count):
            if o + ITEM_HEAD > len(pt):
                raise CryptoError("bad key piece")
            ik = pt[o]
            rnd, off, n = struct.unpack(">IHH", pt[o + 1:o + ITEM_HEAD])
            o += ITEM_HEAD
            if ik not in (I_EK, I_CT) or n == 0 or off + n > KEM_EK or o + n > len(pt):
                raise CryptoError("bad key piece")
            items.append((ik, rnd, off, pt[o:o + n]))
            o += n
        if self.pq:
            for it in items:
                self._on_item(*it)
        return kind, pt[o:]

    def _on_item(self, ik: int, rnd: int, off: int, data: bytes) -> None:
        if ik == I_EK:
            if len(self.th_pending) >= MAX_WAITING_SECRETS:
                return  # enough of their rounds wait for them to say they mixed them in
            if rnd == self.th_round + 1 and self.th_ct is not None:
                # they moved on: they hold our answer for the last round
                self.th_round, self.th_ek, self.th_ct, self.th_cur, self.th_sent = rnd, Asm(), None, 0, 0
            if rnd == self.th_round and self.th_ct is None:
                if self.th_ek.put(off, data) and self.th_ek.full():
                    ek = bytes(self.th_ek.buf)
                    if not kem_ek_ok(ek):
                        self.th_ek = Asm()  # key check failed: forget it and wait for a good one
                        return
                    self.th_ct, ss = kem_encaps(ek)
                    self.th_cur = self.th_sent = 0
                    self.th_pending[rnd] = ss
        elif (rnd == self.my_round and self.my_seed is not None and self.my_sent >= KEM_EK
              and len(self.my_ready) < MAX_WAITING_SECRETS):
            # an answer can only exist once the whole key has left this phone
            self.my_acked = True
            if self.my_ct.put(off, data) and self.my_ct.full():
                self.my_ready[rnd] = kem_decaps(self.my_seed, bytes(self.my_ct.buf))
                self._new_my_round(rnd + 1)

    # ---- copies and storage ----
    def copy(self) -> "Ratchet":
        c = Ratchet.__new__(Ratchet)
        c.__dict__.update(self.__dict__)
        c.skipped = OrderedDict(self.skipped)
        c.my_ct, c.th_ek = self.my_ct.copy(), self.th_ek.copy()
        c.my_ready, c.th_pending = dict(self.my_ready), dict(self.th_pending)
        return c

    def to_json(self) -> str:
        h = lambda b: None if b is None else bytes(b).hex()
        d = {k: (h(v) if isinstance(v, (bytes, bytearray)) or v is None else v)
             for k, v in self.__dict__.items()
             if k not in ("keygen", "skipped", "my_ct", "th_ek", "my_ready", "th_pending")}
        d["skipped"] = [[k[0].hex(), k[1], v[0].hex(), v[1]] for k, v in self.skipped.items()]
        d["my_ct"] = [h(self.my_ct.buf), h(self.my_ct.have)]
        d["th_ek"] = [h(self.th_ek.buf), h(self.th_ek.have)]
        d["my_ready"] = {str(k): v.hex() for k, v in self.my_ready.items()}
        d["th_pending"] = {str(k): v.hex() for k, v in self.th_pending.items()}
        return json.dumps(d, sort_keys=True)

    @classmethod
    def from_json(cls, s: str) -> "Ratchet":
        d = json.loads(s)
        r = cls(d["pq"])
        ints = {"ns", "nr", "pn", "my_round", "my_cur", "my_sent", "my_applied", "send_applied", "th_round",
                "th_cur", "th_sent", "resend_turn", "th_applied", "mixes"}
        for k, v in d.items():
            if k in ("skipped", "my_ct", "th_ek", "my_ready", "th_pending"):
                continue
            r.__dict__[k] = v if (k in ints or isinstance(v, bool) or v is None) else bytes.fromhex(v)
        r.skipped = OrderedDict(((bytes.fromhex(a), n), (bytes.fromhex(m), t)) for a, n, m, t in d["skipped"])
        r.my_ct = Asm(bytes.fromhex(d["my_ct"][0]), bytes.fromhex(d["my_ct"][1]))
        r.th_ek = Asm(bytes.fromhex(d["th_ek"][0]), bytes.fromhex(d["th_ek"][1]))
        r.my_ready = {int(k): bytes.fromhex(v) for k, v in d["my_ready"].items()}
        r.th_pending = {int(k): bytes.fromhex(v) for k, v in d["th_pending"].items()}
        return r


# ---------------- identity, invite, first exchange ----------------
@dataclass
class Identity:
    priv: bytes

    @classmethod
    def from_seed(cls, seed: bytes) -> "Identity":
        if len(seed) < 32:
            raise CryptoError("seed too short")
        return cls(p521_from_seed(seed, L_IDENTITY))

    @property
    def pub(self) -> bytes:
        return p521_pub(self.priv)


INVITE_MAGIC = b"ZWI2"
INVITE_FIXED = 4 + 2 + P521_PUB + P521_PUB + KEM_EK + 32 + 8 + 16


@dataclass
class Invite:
    address: bytes
    ik: bytes
    otk: bytes
    pq_ek: bytes
    secret: bytes
    expiry: int
    invite_id: bytes

    def to_bytes(self) -> bytes:
        return (INVITE_MAGIC + struct.pack(">H", len(self.address)) + self.address + self.ik + self.otk
                + self.pq_ek + self.secret + struct.pack(">Q", self.expiry) + self.invite_id)

    @classmethod
    def from_bytes(cls, b: bytes) -> "Invite":
        if len(b) < 6 or b[:4] != INVITE_MAGIC:
            raise CryptoError("not an invite")
        alen = struct.unpack(">H", b[4:6])[0]
        if len(b) != INVITE_FIXED + alen or alen == 0 or alen > ADDR_FIELD:
            raise CryptoError("bad invite length")
        o = 6
        parts = []
        for n in (alen, P521_PUB, P521_PUB, KEM_EK, 32, 8, 16):
            parts.append(b[o:o + n])
            o += n
        addr, ik, otk, ek, secret, exp, iid = parts
        p521_check(ik)
        p521_check(otk)
        if not kem_ek_ok(ek):
            raise CryptoError("bad ML-KEM key in invite")
        return cls(addr, ik, otk, ek, secret, struct.unpack(">Q", exp)[0], iid)


@dataclass
class InviteRecord:
    """What the maker of an invite keeps until it is used or ends. Erased whole, at once."""
    invite_bytes: bytes
    my_addr: bytes
    otk_priv: bytes
    pq_seed: bytes
    secret: bytes
    expiry: int


ADDR_FIELD = 256
ID_PT_LEN = P521_PUB + 2 + ADDR_FIELD
INIT_HEAD = 16 + P521_PUB + KEM_CT
K_TEXT, K_RECEIPT, K_REACTION, K_CLOSE = 0x01, 0x02, 0x03, 0x7F


def _th0(invite_bytes: bytes, head: bytes) -> bytes:
    return sha512(L_TH0, lp(invite_bytes), head)


def _th(invite_bytes: bytes, head: bytes, enc_id: bytes) -> bytes:
    return sha512(L_TH, lp(invite_bytes), head, enc_id)


def _id_key(dh3: bytes, ss: bytes, secret: bytes, th0: bytes) -> tuple[bytes, bytes]:
    okm = hkdf(dh3 + ss + secret, salt=th0, info=L_INIT_ID, length=44)
    return okm[:32], okm[32:]


def handshake_kdf(dh1: bytes, dh2: bytes, dh3: bytes, ss: bytes, secret: bytes, th: bytes):
    okm = hkdf(dh1 + dh2 + dh3 + ss + secret, salt=th, info=L_HS, length=128)
    return okm[:32], okm[32:64], okm[64:96], okm[96:]  # SK, header key A, next header key B, conv key


def _ad(th: bytes, ik_init: bytes, ik_resp: bytes, addr_init: bytes, addr_resp: bytes) -> bytes:
    return L_AD + th + ik_init + ik_resp + lp(addr_init) + lp(addr_resp)


def safety_number(th: bytes) -> str:
    """60 digits over the whole handshake. Both phones hold the same value or the chat never starts."""
    digest = hashlib.sha512(L_SAFETY + th).digest()[:60]
    return " ".join(f"{int.from_bytes(digest[i:i + 5], 'big') % 100000:05d}" for i in range(0, 60, 5))


def conv_tag(conv_key: bytes, epoch: int) -> bytes:
    return hmac32(conv_key, L_CONVTAG + struct.pack(">I", epoch))[:8]


@dataclass
class Session:
    peer_ik: bytes
    peer_addr: bytes
    my_addr: bytes
    ad: bytes
    conv_key: bytes
    th: bytes
    ratchet: Ratchet
    i_started: bool
    activity: int = 0          # order of "I started it" or "I last received on it"
    last_recv: float = 0.0
    seen: dict = field(default_factory=dict)

    @property
    def peer_id(self) -> str:
        return self.peer_ik.hex()

    def tags(self, now: float) -> list[bytes]:
        e = int(now // EPOCH_S)
        return [conv_tag(self.conv_key, x) for x in (e - 1, e, e + 1)]

    def send(self, kind: int, data: bytes, now: float) -> list[bytes]:
        # Refused before the ratchet moves: key pieces only fill the last memo, so the count is known.
        if -(-(ENC_HEADER_LEN + TAG + 2 + len(data)) // MAX_BODY) > MAX_CHUNKS:
            raise CryptoError("payload needs too many memos")
        wire = self.ratchet.encrypt(kind, data, self.ad)
        return split(T_MSG, conv_tag(self.conv_key, int(now // EPOCH_S)), wire)


def initiate(me: Identity, my_addr: bytes, invite_bytes: bytes, first_text: str, now: float,
             pq: bool = True, keygen=p521_gen) -> tuple[Session, list[bytes]]:
    inv = Invite.from_bytes(invite_bytes)
    if now > inv.expiry - INVITE_SEND_MARGIN_S:
        raise CryptoError("invite has ended or ends within the hour")
    if inv.ik == me.pub:
        raise CryptoError("own invite")
    if not 0 < len(my_addr) <= ADDR_FIELD:
        raise CryptoError("bad address length")
    ek = p521_gen()
    ek_pub = p521_pub(ek)
    dh1, dh2, dh3 = dh(me.priv, inv.otk), dh(ek, inv.ik), dh(ek, inv.otk)
    ct, ss = kem_encaps(inv.pq_ek)
    head = inv.invite_id + ek_pub + ct
    idk, idn = _id_key(dh3, ss, inv.secret, _th0(invite_bytes, head))
    enc_id = aead_seal(idk, idn, me.pub + struct.pack(">H", len(my_addr)) + my_addr.ljust(ADDR_FIELD, b"\0"), head)
    th = _th(invite_bytes, head, enc_id)
    sk, hka, nhkb, conv_key = handshake_kdf(dh1, dh2, dh3, ss, inv.secret, th)
    ad = _ad(th, me.pub, inv.ik, my_addr, inv.address)
    rs = Ratchet.init_initiator(sk, inv.otk, hka, nhkb, pq, keygen)
    first = rs.encrypt(K_TEXT, first_text.encode(), ad, prefix=INIT_HEAD + ID_PT_LEN + TAG)
    sess = Session(inv.ik, inv.address, my_addr, ad, conv_key, th, rs, True)
    return sess, split(T_INIT, rand(8), head + enc_id + first)


def respond(me: Identity, rec: InviteRecord, payload: bytes, now: float,
            pq: bool = True, keygen=p521_gen) -> tuple[Session, int, bytes]:
    if now > rec.expiry:   # now is the chain time of the block that mined the first message
        raise CryptoError("invite has ended")
    if len(payload) < INIT_HEAD + ID_PT_LEN + TAG + ENC_HEADER_LEN + TAG + 2:
        raise CryptoError("first message too short")
    head = payload[:INIT_HEAD]
    ek_pub, ct = head[16:16 + P521_PUB], head[16 + P521_PUB:]
    enc_id = payload[INIT_HEAD:INIT_HEAD + ID_PT_LEN + TAG]
    first = payload[INIT_HEAD + ID_PT_LEN + TAG:]
    dh3 = dh(rec.otk_priv, ek_pub)
    ss = kem_decaps(rec.pq_seed, ct)
    idk, idn = _id_key(dh3, ss, rec.secret, _th0(rec.invite_bytes, head))
    idpt = aead_open(idk, idn, enc_id, head)
    peer_ik = idpt[:P521_PUB]
    alen = struct.unpack(">H", idpt[P521_PUB:P521_PUB + 2])[0]
    if alen == 0 or alen > ADDR_FIELD:
        raise CryptoError("bad address length")
    peer_addr = idpt[P521_PUB + 2:P521_PUB + 2 + alen]
    if peer_ik == me.pub:
        raise CryptoError("own identity")
    dh1, dh2 = dh(rec.otk_priv, peer_ik), dh(me.priv, ek_pub)
    th = _th(rec.invite_bytes, head, enc_id)
    sk, hka, nhkb, conv_key = handshake_kdf(dh1, dh2, dh3, ss, rec.secret, th)
    ad = _ad(th, peer_ik, me.pub, peer_addr, rec.my_addr)
    rs = Ratchet.init_responder(sk, rec.otk_priv, hka, nhkb, pq, keygen)
    sess = Session(peer_ik, peer_addr, rec.my_addr, ad, conv_key, th, rs, False)
    kind, data = rs.decrypt(first, ad, now)
    return sess, kind, data


@dataclass
class Event:
    kind: str
    peer_id: str | None = None
    data: bytes = b""


class Inbox:
    """One profile: identity, open invites, sessions. Feed it every 512-byte memo with the chain time."""

    def __init__(self, identity: Identity, pq: bool = True):
        self.me = identity
        self.pq = pq
        self.invites: dict[bytes, InviteRecord] = {}
        self.sessions: dict[str, list[Session]] = {}
        self.reasm = Reassembler()
        self._tick = 0

    def _bump(self, s: Session) -> None:
        self._tick += 1
        s.activity = self._tick

    def create_invite(self, my_addr: bytes, now: float, life: int = INVITE_LIFE_S) -> bytes:
        if not 0 < len(my_addr) <= ADDR_FIELD:
            raise CryptoError("bad address length")
        otk = p521_gen()
        seed, ek = kem_gen()
        inv = Invite(my_addr, self.me.pub, p521_pub(otk), ek, rand(32), int(now) + life, rand(16))
        b = inv.to_bytes()
        self.invites[inv.invite_id] = InviteRecord(b, my_addr, otk, seed, inv.secret, inv.expiry)
        return b

    def active(self, peer_id: str) -> Session:
        return max(self.sessions[peer_id], key=lambda s: s.activity)

    def _add(self, s: Session, now: float) -> None:
        lst = self.sessions.setdefault(s.peer_id, [])
        lst.append(s)
        s.last_recv = now
        self._bump(s)
        while len(lst) > MAX_SESSIONS_PER_CONTACT:
            lst.remove(min(lst, key=lambda x: x.activity))

    def start_from_invite(self, invite_bytes: bytes, my_addr: bytes, text: str, now: float) -> tuple[str, list[bytes]]:
        sess, memos = initiate(self.me, my_addr, invite_bytes, text, now, self.pq)
        self._add(sess, now)
        return sess.peer_id, memos

    def send_text(self, peer_id: str, text: str, now: float) -> list[bytes]:
        return self.active(peer_id).send(K_TEXT, text.encode(), now)

    def remove_contact(self, peer_id: str) -> bool:
        """Erases every chat with this contact: keys, state, everything held here. Sends nothing.
        Later messages from them are dropped unread. Returns False if there is no such contact."""
        return self.sessions.pop(peer_id, None) is not None

    def close_chat(self, peer_id: str, now: float) -> list[bytes]:
        """One message that says the chat is closed (K_CLOSE), then the same erasing. The message
        is encrypted and authenticated like every other, so only the contact can end a chat.
        KeyError for an unknown contact."""
        memos = self.active(peer_id).send(K_CLOSE, b"", now)
        del self.sessions[peer_id]
        return memos

    def expire(self, now: float) -> None:
        for k in [k for k, r in self.invites.items() if now > r.expiry]:
            del self.invites[k]
        for pid, lst in self.sessions.items():
            act = max(lst, key=lambda s: s.activity)
            lst[:] = [s for s in lst if s is act or now - s.last_recv <= SPARE_SESSION_TTL_S]
            for s in lst:
                s.seen = {k: v for k, v in s.seen.items() if now - v < SEEN_TTL_S}
                s.ratchet.purge(now)

    def receive(self, memo: bytes, now: float) -> Event | None:
        env = Envelope.decode(memo)
        if env is None:
            return None
        done = self.reasm.add(env, now)
        if done is None:
            return None
        t, tag, msg_id, payload = done
        self.expire(now)
        try:
            if t == T_INIT:
                rec = self.invites.get(payload[:16])
                if rec is None:
                    return None
                sess, kind, data = respond(self.me, rec, payload, now, self.pq)
                if kind != K_TEXT:
                    return None                  # a chat starts with a text; the invite stays
                del self.invites[payload[:16]]   # one invite, one contact; its keys are gone
                self._add(sess, now)
                return Event("new_session", sess.peer_id, data)
            if t == T_MSG:
                for lst in self.sessions.values():
                    for s in lst:
                        if tag not in s.tags(now) or msg_id.hex() in s.seen:
                            continue
                        try:
                            kind, data = s.ratchet.decrypt(payload, s.ad, now)
                        except CryptoError:
                            continue
                        s.seen[msg_id.hex()] = now
                        s.last_recv = now
                        self._bump(s)
                        name = {K_TEXT: "message", K_RECEIPT: "receipt", K_REACTION: "reaction",
                                K_CLOSE: "closed"}.get(kind)
                        return Event(name, s.peer_id, data) if name else None
        except (CryptoError, KeyError, ValueError, struct.error):
            return None
        return None


# ---------------- cost ----------------
def actions(memos: int) -> int:
    return max(2, memos + 1)   # one output per memo plus change; ZIP 317 counts at least two


def fee_zat(memos: int, per_action: int) -> int:
    return actions(memos) * per_action
