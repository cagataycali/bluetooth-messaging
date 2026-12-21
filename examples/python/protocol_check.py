"""A second implementation of the protocol, following docs/PROTOCOL.md, checked against the real library.

It uses none of the library's code to build or read packets, only `cryptography` (pip install cryptography):

1. the test vectors in the document are computed again,
2. two real devices talk to each other, and everything they send is decoded, including the handshake and the text,
3. this implementation itself talks to a real device: handshake in both directions, text, a file and a publication,
4. two devices of this implementation talk to each other through a real one that passes their packets on.

    python protocol_check.py
"""
from __future__ import annotations

import hashlib
import hmac
import os
import pathlib
import re
import struct
import time

from cryptography.exceptions import InvalidSignature, InvalidTag
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

ANNOUNCE, PUBLISH, HANDSHAKE, DATA, BULK, RESET, SEEK = range(1, 8)
PROBE, PROBE_OK, HELLO, HAVE, WANT, PRUNE = range(0x21, 0x27)  # control frames
CHANNEL, KEYS, URGENT, LIVE, TIME, OTHER = 1, 2, 4, 8, 16, 64 | 128  # flags of a publication
REACH = 30
OFFER, CHUNK, ACK, CANCEL, DATAGRAM = range(1, 6)


# ---- Section 2: identity ----

def blake2b(n: int, m: bytes, key: bytes = b"") -> bytes:
    return hashlib.blake2b(m, digest_size=n, key=key).digest()


def peer_id(ed: bytes, dh: bytes) -> bytes:
    return blake2b(16, b"btm-id-v1" + ed + dh)


def public(dh: X25519PrivateKey) -> bytes:
    return dh.public_key().public_bytes_raw()


class Keys:
    def __init__(self, seed: bytes):
        self.sign = Ed25519PrivateKey.from_private_bytes(blake2b(32, b"btm-ed25519-v1", seed))
        self.dh = X25519PrivateKey.from_private_bytes(blake2b(32, b"btm-x25519-v1", seed))
        self.ed_pub, self.dh_pub = self.sign.public_key().public_bytes_raw(), public(self.dh)
        self.id = peer_id(self.ed_pub, self.dh_pub)


# ---- Section 4: frames ----

class Link:
    """Both directions of one connection, from one side."""

    def __init__(self, size: int):
        self.size, self.tx_seq, self.rx_seq, self.packet = size, 0, 0, None

    def cut(self, packet: bytes) -> list[bytes]:
        step, out = self.size - 1, []
        for i in range(0, len(packet), step):
            flags = (0x80 if i == 0 else 0) | (0x40 if i + step >= len(packet) else 0)
            out.append(bytes([flags | self.tx_seq % 32]) + packet[i:i + step])
            self.tx_seq += 1
        return out

    def join(self, frame: bytes) -> bytes | None:
        head = frame[0]
        if head & 0x20:
            return None  # a control frame is not part of a packet
        if head & 0x80:
            self.packet = b""
        elif self.packet is None or head & 31 != (self.rx_seq + 1) % 32:
            self.packet = None
            return None
        self.rx_seq, self.packet = head & 31, self.packet + frame[1:]
        if len(self.packet) > 511:
            self.packet = None
        if not head & 0x40 or self.packet is None:
            return None
        done, self.packet = self.packet, None
        return done


# ---- Sections 5, 6 and 10: packets ----

def still(p: bytes) -> bytes:
    """The packet with byte 1 as zero: this is what is signed and authenticated."""
    return p[:1] + b"\0" + p[2:]


def header(kind: int, number: int, source: bytes, to: bytes = b"") -> bytes:
    return struct.pack("<BBI", 2 << 4 | kind, 0, number) + source + to


def signed_ok(p: bytes, ed: bytes) -> bool:
    try:
        Ed25519PublicKey.from_public_bytes(ed).verify(p[-64:], still(p)[:-64])
        return True
    except InvalidSignature:
        return False


def read_announcement(p: bytes) -> dict:
    ed, dh, (caps, n) = p[22:54], p[54:86], struct.unpack_from("<HB", p, 86)
    assert n <= 32 and len(p) >= 89 + n + 64, "lengths"
    assert peer_id(ed, dh) == p[6:22], "the keys do not belong to the ID"
    assert signed_ok(p, ed), "signature"
    at, end = 89 + n, len(p) - 64
    count = p[at]
    near, at = [p[at + 1 + 4 * i:at + 5 + 4 * i] for i in range(count)], at + 1 + 4 * count
    assert at + 7 <= end, "the neighbours do not fit"
    flags, reach, v, stamp = struct.unpack_from("<BBBI", p, at)
    assert not flags & 2 or at + 15 <= end, "the nonce does not fit"
    assert p[1] <= reach, "it cannot have more hops left than at the start"
    v = v or 120
    return {"id": p[6:22], "ed": ed, "dh": dh, "caps": caps, "name": p[89:89 + n].decode(), "near": near, "hops": reach - p[1],
            "interval": v / 4 if v < 128 else 32 + (v - 128) * 8, "stamp": stamp, "timed": bool(flags & 1),
            "nonce": p[at + 7:at + 15] if flags & 2 else None}


def rotl(x: int, n: int) -> int:
    return (x << n | x >> 32 - n) & 0xFFFFFFFF


def hchacha20(key: bytes, nonce: bytes) -> bytes:
    """XChaCha20 derives a key from the first 16 nonce bytes; `cryptography` only has the second half."""
    s = list(struct.unpack("<16I", b"expand 32-byte k" + key + nonce))
    for _ in range(10):
        for a, b, c, d in ((0, 4, 8, 12), (1, 5, 9, 13), (2, 6, 10, 14), (3, 7, 11, 15),
                           (0, 5, 10, 15), (1, 6, 11, 12), (2, 7, 8, 13), (3, 4, 9, 14)):
            for x, y, z, r in ((a, b, d, 16), (c, d, b, 12), (a, b, d, 8), (c, d, b, 7)):
                s[x] = (s[x] + s[y]) & 0xFFFFFFFF
                s[z] = rotl(s[z] ^ s[x], r)
    return struct.pack("<8I", *s[:4], *s[12:])


def read_publication(p: bytes, ed: bytes | None, keys: list[bytes] = []) -> dict | None:
    """None if none of the channel keys fits, or if a later version wrote it. ed is the author's key if it is known."""
    flags, at, when = p[22], 23, 0
    if flags & TIME:
        when, at = struct.unpack_from("<I", p, at)[0], at + 4
    if flags & KEYS:
        assert peer_id(p[at:at + 32], p[at + 32:at + 64]) == p[6:22], "the keys do not belong to the ID"
        ed, at = ed or p[at:at + 32], at + 64
    assert signed_ok(p, ed), "signature"
    if flags & OTHER:
        return None
    body = p[at:-64]
    if flags & CHANNEL:
        nonce, mac, sealed, body = body[:24], body[24:40], body[40:], None
        for k in keys:
            try:
                body = ChaCha20Poly1305(hchacha20(k, nonce[:16])).decrypt(bytes(4) + nonce[16:], sealed + mac, still(p)[:23])
            except InvalidTag:
                continue
        if body is None:
            return None
    n = body[0]
    assert 1 <= n <= 63 and len(body) >= 1 + n, "topic"
    return {"topic": body[1:1 + n].decode(), "data": body[1 + n:], "secret": bool(flags & CHANNEL), "urgent": bool(flags & URGENT),
            "time": when, "keys": bool(flags & KEYS)}


# ---- Section 11: the handshake, Noise_XX_25519_ChaChaPoly_BLAKE2b ----

def mac(key: bytes, m: bytes) -> bytes:
    return hmac.new(key, m, hashlib.blake2b).digest()


def hkdf(ck: bytes, d: bytes) -> tuple[bytes, bytes]:
    t = mac(ck, d)
    o1 = mac(t, b"\1")
    return o1, mac(t, o1 + b"\2")


def nonce(n: int) -> bytes:
    return bytes(4) + struct.pack("<Q", n)


class Noise:
    """One side of a handshake. With the private keys of one side it can also follow a recorded one."""

    def __init__(self, initiator_id: bytes, responder_id: bytes, e: X25519PrivateKey):
        self.h = self.ck = b"Noise_XX_25519_ChaChaPoly_BLAKE2b".ljust(64, b"\0")
        self.k, self.n, self.e = None, 0, e
        self.mix_hash(b"btm-hs-v1" + initiator_id + responder_id)

    def mix_hash(self, d: bytes) -> None:
        self.h = blake2b(64, self.h + d)

    def mix_key(self, private: X25519PrivateKey, other: bytes) -> None:
        self.ck, t = hkdf(self.ck, private.exchange(X25519PublicKey.from_public_bytes(other)))  # refuses an all-zero result
        self.k, self.n = t[:32], 0

    def seal(self, p: bytes) -> bytes:
        c = ChaCha20Poly1305(self.k).encrypt(nonce(self.n), p, self.h) if self.k else p
        self.n += 1
        self.mix_hash(c)
        return c

    def open(self, c: bytes) -> bytes:
        p = ChaCha20Poly1305(self.k).decrypt(nonce(self.n), c, self.h) if self.k else c
        self.n += 1
        self.mix_hash(c)
        return p

    def split(self) -> tuple[bytes, bytes]:
        k1, k2 = hkdf(self.ck, b"")
        return k1[:32], k2[:32]


def initiator(me: Keys, other_id: bytes, e: X25519PrivateKey):
    """Generator: yields message 1, is sent message 2, yields message 3, then (k1, k2, public keys of the other side)."""
    s = Noise(me.id, other_id, e)
    s.mix_hash(public(e))
    m = yield public(e) + s.seal(b"")
    re = m[:32]
    s.mix_hash(re)
    s.mix_key(e, re)
    rs = s.open(m[32:80])
    s.mix_key(e, rs)
    ed = s.open(m[80:])
    assert peer_id(ed, rs) == other_id, "somebody else answered"
    out = s.seal(me.dh_pub)
    s.mix_key(me.dh, re)
    yield out + s.seal(me.ed_pub)
    yield (*s.split(), ed, rs)


def responder(me: Keys, other_id: bytes, e: X25519PrivateKey, m: bytes):
    """Generator: yields message 2, is sent message 3, yields the same as above."""
    s = Noise(other_id, me.id, e)
    re = m[:32]
    s.mix_hash(re)
    s.open(m[32:])
    s.mix_hash(public(e))
    s.mix_key(e, re)
    out = s.seal(me.dh_pub)
    s.mix_key(me.dh, re)
    m = yield public(e) + out + s.seal(me.ed_pub)
    rs = s.open(m[:48])
    s.mix_key(e, rs)
    ed = s.open(m[48:])
    assert peer_id(ed, rs) == other_id, "somebody else answered"
    yield (*s.split(), ed, rs)


# ---- Sections 12 and 13: sessions and payloads ----

def seal(key: bytes, tag: bytes, counter: int, head: bytes, payload: bytes) -> bytes:
    head += tag + struct.pack("<I", counter)
    return head + ChaCha20Poly1305(key).encrypt(nonce(counter), payload, still(head))


def unseal(key: bytes, p: bytes) -> tuple[int, bytes]:
    counter, = struct.unpack_from("<I", p, 42)
    return counter, ChaCha20Poly1305(key).decrypt(nonce(counter), p[46:], still(p)[:46])


def read_payload(b: bytes) -> dict:
    t = b[0]
    if t == OFFER:
        x, kind, flags, size, chunk, m, f = struct.unpack_from("<IBBQHBB", b, 1)
        content = b[19 + m + f:] if flags & 1 else None
        assert content is None or len(content) == size
        return {"type": "offer", "transfer": x, "kind": kind, "size": size, "chunk": chunk, "mime": b[19:19 + m].decode(),
                "name": b[19 + m:19 + m + f].decode(), "content": content}
    if t == CHUNK:
        x, i = struct.unpack_from("<II", b, 1)
        return {"type": "chunk", "transfer": x, "index": i, "content": b[9:]}
    if t == ACK:
        x, state, window, cumulative, bitmap = struct.unpack_from("<IBBIQ", b, 1)
        return {"type": "ack", "transfer": x, "state": ("pending", "active", "done")[state], "window": window,
                "cumulative": cumulative, "bitmap": bitmap}
    if t == CANCEL:
        x, reason, to_sender = struct.unpack_from("<IBB", b, 1)
        return {"type": "cancel", "transfer": x, "reason": reason, "to_sender": bool(to_sender)}
    if t == DATAGRAM:
        return {"type": "datagram", "content": b[1:]}
    return {"type": "unknown"}


def make_offer(x: int, kind: int, mime: bytes, name: bytes, size: int, content: bytes | None) -> bytes:
    return struct.pack("<BIBBQHBB", OFFER, x, kind, content is not None, size, 440, len(mime), len(name)) + mime + name + (content or b"")


def make_ack(x: int, state: int, cumulative: int = 0, bitmap: int = 0) -> bytes:
    return struct.pack("<BIBBIQ", ACK, x, state, 64, cumulative, bitmap)


# ---- 1: the test vectors of the document ----

def check_vectors() -> None:
    text = (pathlib.Path(__file__).resolve().parents[2] / "docs" / "PROTOCOL.md").read_text()
    v = {k: bytes.fromhex(x) for k, x in re.findall(r"^(\w+) += ([0-9a-f]+)$", text, re.M)}
    a, b = Keys(v["seed_a"]), Keys(v["seed_b"])
    for k, n in ((a, "a"), (b, "b")):
        assert (k.ed_pub, k.dh_pub, k.id) == (v[f"ed25519_{n}"], v[f"x25519_{n}"], v[f"id_{n}"])
    assert Keys(v["seed_c"]).id == v["id_c"]
    info = read_announcement(v["announce_a"])
    assert (info["name"], info["caps"], info["ed"], info["near"], info["hops"]) == ("Ada", 3, a.ed_pub, [], 0)
    assert v["hello_b"][0] == HELLO and info["nonce"] == v["hello_b"][1:] and info["timed"] and info["interval"] == 30
    info = read_announcement(v["announce_a_to_all"])
    assert (info["near"], info["nonce"], info["stamp"]) == ([b.id[:4]], None, 1765000000)
    i = initiator(a, b.id, X25519PrivateKey.from_private_bytes(v["ephemeral_a"]))
    m1, tag = next(i), v["handshake_1"][39:43]
    r = responder(b, a.id, X25519PrivateKey.from_private_bytes(v["ephemeral_b"]), m1)
    m2 = next(r)
    m3 = i.send(m2)
    for step, (source, to, m) in enumerate(((a, b, m1), (b, a, m2), (a, b, m3)), 1):
        p = v[f"handshake_{step}"]
        assert still(p) == header(HANDSHAKE, int.from_bytes(p[2:6], "little"), source.id, to.id) + bytes([step]) + tag + m
    k1, k2, *_ = next(i)
    assert r.send(m3)[:2] == (k1, k2) == (v["k1"], v["k2"])
    _, offer = unseal(k1, v["text"])
    assert read_payload(offer)["content"] == b"hello" and read_payload(offer)["mime"] == "text/plain"
    # The other way round: the same input must give the same bytes.
    assert still(seal(k1, tag, 0, v["text"][:38], offer)) == still(v["text"])
    assert read_payload(unseal(k2, v["ack"])[1])["state"] == "done"
    plain, secret = read_publication(v["publish"], None), read_publication(v["publish_channel"], a.ed_pub, [v["channel_key"]])
    assert (plain["topic"], plain["data"], plain["secret"], plain["urgent"], plain["keys"]) == ("lab/temp", b"21.5", False, False, True)
    assert (secret["topic"], secret["data"], secret["secret"]) == ("lab/temp", b"21.5", True)
    assert read_publication(v["publish_channel"], a.ed_pub) is None
    assert read_publication(v["publish_urgent"], None)["urgent"] and plain["time"] == secret["time"] > 1765000000
    numbers = [v[k][2:6] for k in ("announce_a_to_all", "publish_urgent")]
    assert v["have"] == bytes([HAVE]) + b"".join(a.id[:6] + n + b"\0" for n in numbers)
    assert v["want"] == bytes([WANT]) + b"".join(a.id[:6] + n for n in numbers) and v["prune"] == bytes([PRUNE]) + v["id_c"][:6]
    print(f"1. {len(v)} test vectors agree")


# ---- 2: listen to two real devices ----

def check_listening(size: int) -> None:
    from bluetooth_messaging import node

    # The only help from outside: note the random numbers of the library, to learn the ephemeral keys of the handshake.
    secrets, real = {}, os.urandom

    def noted(n):
        r = real(n)
        if n == 32:
            secrets[public(X25519PrivateKey.from_private_bytes(r))] = X25519PrivateKey.from_private_bytes(r)
        return r

    class Os:  # stands in for the os module inside the binding
        urandom = staticmethod(noted)
        def __getattr__(self, name): return getattr(os, name)

    ours, theirs = node.Identity.new(), node.Identity.new()
    text = "Text that only Ben can read"
    saved, node.os = node.os, Os()
    try:
        a = node.Node(ours, "Ada", read=lambda x, off, n: text.encode()[off:off + n])
        b = node.Node(theirs, "Ben")
        a.link_up(0, True, size), b.link_up(0, False, size)
        a.send(b.id, 1, "text/plain", "", len(text), None)
        a.publish("lab/temp", b"21.5", None)
        wire = []
        for _ in range(20):
            for who, far in ((a, b), (b, a)):
                who.tick()
                while f := who.link_next(0):
                    wire.append((who is a, f))
                    far.link_rx(0, f)
    finally:
        node.os = saved

    ka, kb, links, seen = Keys(ours.seed), Keys(theirs.seed), {True: Link(size), False: Link(size)}, []
    asked = {}
    assert ka.id.hex() == ours.id and kb.id.hex() == theirs.id
    keys = {True: None, False: None}
    for from_a, f in wire:
        if f[0] == HELLO:
            asked[from_a] = f[1:]
        if (p := links[from_a].join(f)) is None:
            continue
        kind, source = p[0] & 7, p[6:22]
        assert p[0] >> 4 == 2 and not p[0] & 8 and p[1] == REACH and source == (ka if from_a else kb).id
        if kind == ANNOUNCE:
            info = read_announcement(p)
            assert info["nonce"] in (None, asked[not from_a]) and info["hops"] == 0 and abs(info["stamp"] - time.time()) < 10
            seen.append(f"announcement of {info['name']}" + (" with nonce" if info["nonce"] else ""))
        elif kind == PUBLISH:
            seen.append(f"publication: {read_publication(p, None)['topic']}")
        elif kind == HANDSHAKE:
            step, m = p[38], p[43:]
            if step == 1:
                follow = initiator(ka, kb.id, secrets[m[:32]])
                assert next(follow) == m
            elif step == 2:
                third = follow.send(m)
            else:
                assert third == m
                k1, k2, *_ = next(follow)
                keys = {True: k1, False: k2}
            seen.append(f"handshake {step}")
        elif kind in (DATA, BULK):
            d = read_payload(unseal(keys[from_a], p)[1])
            seen.append(f"{d['type']}: {d['content'].decode() if d.get('content') else d.get('state')}")
    assert {"announcement of Ada with nonce", "announcement of Ben with nonce", "handshake 3", f"offer: {text}", "ack: done", "publication: lab/temp"} <= set(seen)
    print(f"2. frames of {size:3} bytes: " + ", ".join(dict.fromkeys(seen)))


# ---- 3: talk to a real device ----

class Peer:
    """This implementation as a device of its own. Small on purpose: one link, one partner, no lost frames."""

    def __init__(self, name: str, lib, size: int, link: int = 0):
        self.k, self.name, self.lib, self.at, self.link = Keys(os.urandom(32)), name, lib, link, Link(size)
        self.casts, self.number, self.counter = int(time.time()) * 16 % 2**32, 0, 0  # packets to everyone count on their own
        self.hello = os.urandom(8)
        self.other = self.neighbour = self.shake = self.tag = None
        self.got, self.published, self.files, self.people, self.offered = [], [], {}, {}, []

    def send(self, p: bytes) -> None:
        for f in self.link.cut(p[:1] + bytes([REACH]) + p[2:]):
            self.lib.link_rx(self.at, f)

    def control(self, kind: int, content: bytes) -> None:
        self.lib.link_rx(self.at, bytes([kind]) + content)

    def head(self, kind: int, to: bytes = b"") -> bytes:
        self.number += 1
        return header(kind, self.number, self.k.id, to)

    def signed(self, kind: int, content: bytes) -> None:
        self.casts += 1
        p = header(kind, self.casts, self.k.id) + content
        self.send(p + self.k.sign.sign(p))

    def announce(self, nonce: bytes = b"") -> None:
        name = self.name.encode()
        self.signed(ANNOUNCE, self.k.ed_pub + self.k.dh_pub + struct.pack("<HB", 1, len(name)) + name + b"\0" +
                    struct.pack("<BBBI", 1 | (2 if nonce else 0), REACH, 120, int(time.time())) + nonce)

    def publish(self, topic: str, data: bytes, key: bytes | None = None, urgent: bool = False, more: int = 0) -> None:
        flags, body = KEYS | TIME | (CHANNEL if key else 0) | (URGENT if urgent else 0) | more, bytes([len(topic)]) + topic.encode() + data
        if key:
            n = os.urandom(24)
            c = ChaCha20Poly1305(hchacha20(key, n[:16])).encrypt(
                bytes(4) + n[16:], body, header(PUBLISH, self.casts + 1, self.k.id) + bytes([flags]))
            body = n + c[-16:] + c[:-16]
        self.signed(PUBLISH, struct.pack("<BI", flags, int(time.time())) + self.k.ed_pub + self.k.dh_pub + body)

    def handshake(self, step: int, m: bytes) -> None:
        self.send(self.head(HANDSHAKE, self.other) + bytes([step]) + self.tag + m)

    def connect(self) -> None:
        self.tag, self.shake = os.urandom(4), initiator(self.k, self.other, X25519PrivateKey.generate())
        self.handshake(1, next(self.shake))

    def secret(self, payload: bytes, kind: int = DATA) -> None:
        self.send(seal(self.tx, self.tag, self.counter, self.head(kind, self.other), payload))
        self.counter += 1

    def receive(self) -> None:
        while f := self.lib.link_next(self.at):
            if f[0] == HELLO:
                self.announce(f[1:])
            elif f[0] == HAVE:
                self.offered += [f[i:i + 11] for i in range(1, len(f), 11)]
            elif p := self.link.join(f):
                self.packet(p)

    def packet(self, p: bytes) -> None:
        kind, source = p[0] & 7, p[6:22]
        if kind == ANNOUNCE:
            info = self.people[source] = read_announcement(p)
            if info["nonce"] == self.hello:
                self.neighbour = source
            assert info["hops"] or self.neighbour == source, "no proof of who is at the other end"
        elif kind == PUBLISH:
            self.published.append(read_publication(p, None, [bytes(32)]))
        elif kind == HANDSHAKE:
            step, tag, m = p[38], p[39:43], p[43:]
            if step == 1:
                self.tag, self.shake = tag, responder(self.k, self.other, X25519PrivateKey.generate(), m)
                self.handshake(2, next(self.shake))
            elif step == 2:
                self.handshake(3, self.shake.send(m))
                self.tx, self.rx, *_ = next(self.shake)
                self.counter = 0
            else:
                self.rx, self.tx, *_ = self.shake.send(m)
                self.counter = 0
        elif kind in (DATA, BULK):
            assert p[38:42] == self.tag
            self.payload(read_payload(unseal(self.rx, p)[1]))

    def payload(self, d: dict) -> None:
        x = d.get("transfer")
        if d["type"] == "offer" and d["content"] is not None:
            self.got.append(d["content"])
            self.secret(make_ack(x, 2))
        elif d["type"] == "offer":
            self.files[x] = (d, {})
            self.secret(make_ack(x, 1))
        elif d["type"] == "chunk":
            o, parts = self.files[x]
            parts[d["index"]] = d["content"]
            if len(parts) == (o["size"] - 1) // o["chunk"] + 1:
                self.got.append(b"".join(parts[i] for i in sorted(parts)))
                return self.secret(make_ack(x, 2))
            cumulative = next(i for i in range(len(parts) + 1) if i not in parts)
            bitmap = sum(1 << i - cumulative - 1 for i in parts if i > cumulative)
            self.secret(make_ack(x, 1, cumulative, bitmap))
        elif d["type"] != "unknown":
            self.got.append(d)


def check_talking(size: int, we_start: bool) -> None:
    from bluetooth_messaging.node import Identity, Node
    from bluetooth_messaging._core import lib as c

    blob = os.urandom(30_001)
    sources = {}
    real = Node(Identity.new(), "Real", read=lambda x, off, n: sources[x][off:off + n])
    me = Peer("Second", real, size)
    real.link_up(0, False, size)

    def run(until, seconds=20):
        end = time.monotonic() + seconds
        while not until():
            assert time.monotonic() < end, "nothing happened"
            real.tick()
            me.receive()
            time.sleep(0.001)

    def events(t):
        return [e for e in real.pending if e["type"] == t]

    me.control(HELLO, me.hello)
    run(lambda: me.neighbour)
    me.other = me.neighbour
    assert me.people[me.other]["name"] == "Real"
    run(lambda: events(c.BTM_EV_LINK_PEER))  # the library, too, knows who is here
    real.subscribe("lab/**")
    real.add_channel(bytes(32))
    if we_start:
        me.connect()
        run(lambda: events(c.BTM_EV_SESSION))
        me.secret(make_offer(1, 1, b"text/plain", b"", 5, b"hello"))
        assert events(c.BTM_EV_MESSAGE)[0]["data"] == b"hello"
    for content, kind, name in ((b"from the library", 1, ""), (blob, 5, "x.bin")):
        x = real.send(me.k.id.hex(), kind, "", name, len(content), 10)
        sources[x] = content
        run(lambda: len(events(c.BTM_EV_DELIVERED)) == len(sources))
    assert me.got[-2:] == [b"from the library", blob]
    if not we_start:  # a message in chunks in the other direction
        me.secret(make_offer(7, 5, b"", b"y.bin", len(blob), None))
        for i in range(0, len(blob), 440):
            me.secret(struct.pack("<BII", CHUNK, 7, i // 440) + blob[i:i + 440], BULK)
            me.receive()
        run(lambda: events(c.BTM_EV_RECEIVED))
        assert b"".join(e["data"] for e in sorted(events(c.BTM_EV_CHUNK), key=lambda e: e["offset"])) == blob
    me.publish("lab/open", b"1")
    me.publish("lab/secret", b"2", bytes(32))
    me.publish("lab/help", b"3", urgent=True)
    got = [(e["topic"], e["data"], e["encrypted"], e["urgent"]) for e in events(c.BTM_EV_PUBLISH)]
    assert got == [("lab/open", b"1", False, False), ("lab/secret", b"2", True, False), ("lab/help", b"3", False, True)]
    assert all(abs(e["time"] - time.time()) < 60 for e in events(c.BTM_EV_PUBLISH))
    real.publish("lab/answer", b"4", bytes(32))
    run(lambda: me.published)
    assert [(e["topic"], e["data"], e["secret"]) for e in me.published] == [("lab/answer", b"4", True)]
    print(f"3. frames of {size:3} bytes, {'we' if we_start else 'the library'} started: text, {len(blob)} bytes in chunks and publications arrived")


# ---- 4: through a real device ----

def check_relay(size: int) -> None:
    from bluetooth_messaging._core import lib as c
    from bluetooth_messaging.node import Identity, Node

    real = Node(Identity.new(), "Relay")
    ada, ben = Peer("Ada", real, size, 0), Peer("Ben", real, size, 1)
    for p in (ada, ben):
        real.link_up(p.at, False, size)

    def run(until, seconds=10):
        end = time.monotonic() + seconds
        while not until():
            assert time.monotonic() < end, "nothing happened"
            real.tick()
            ada.receive(), ben.receive()
            time.sleep(0.001)

    def offer() -> bytes | None:  # what the relay has from Ada
        return next((h for h in reversed(ben.offered) if h[:6] == ada.k.id[:6]), None)

    for p in (ada, ben):
        p.control(HELLO, p.hello)
    run(lambda: ada.neighbour and ben.neighbour)
    ada.announce()
    ben.announce()
    run(lambda: ben.k.id in ada.people and (ada.k.id in ben.people or offer()))
    if ada.k.id not in ben.people:
        ben.control(WANT, offer()[:10])
    run(lambda: ada.k.id in ben.people)
    assert ada.people[ben.k.id]["hops"] == ben.people[ada.k.id]["hops"] == 1
    ada.other, ben.other = ben.k.id, ada.k.id

    ada.connect()  # addressed packets
    run(lambda: ada.tag and hasattr(ben, "rx"))
    ada.secret(make_offer(1, 1, b"text/plain", b"", 5, b"hello"))
    run(lambda: ben.got and ada.got)
    assert ben.got == [b"hello"] and ada.got[0]["state"] == "done"

    ada.publish("lab/1", b"in full")
    run(lambda: len(ben.published) == 1)
    ben.control(PRUNE, ada.k.id[:6])  # from now on only HAVE
    ben.offered.clear()
    ada.publish("lab/2", b"on request")
    run(offer)
    assert len(ben.published) == 1 and (size < 23 or offer()[6:] == struct.pack("<IB", ada.casts, 0))
    ben.control(WANT, ada.k.id[:6] + struct.pack("<I", ada.casts))
    run(lambda: len(ben.published) == 2)
    ada.publish("lab/3", b"in full again")
    run(lambda: len(ben.published) == 3)
    ben.control(PRUNE, ada.k.id[:6])
    ada.publish("lab/4", b"urgent ones always in full", urgent=True)
    run(lambda: len(ben.published) == 4)
    assert [e["topic"] for e in ben.published] == ["lab/1", "lab/2", "lab/3", "lab/4"]

    ben.control(WANT, ada.k.id[:6] + struct.pack("<I", ada.casts))  # ends the PRUNE, and brings the last one again
    run(lambda: len(ben.published) == 5)
    real.subscribe("new/**")
    for more in (32, 64, 128):  # from a later version: passed on, and only shown if the content is what we know
        ada.publish(f"new/{more}", b"", more=more)
    run(lambda: len(ben.published) == 8)
    assert ben.published[5]["topic"] == "new/32" and ben.published[6:] == [None, None]
    assert [e["topic"] for e in real.pending if e["type"] == c.BTM_EV_PUBLISH] == ["new/32"]

    before = ada.people[real_id := bytes.fromhex(real.id)]
    ada.send(ada.head(SEEK, real_id))  # where are you?
    run(lambda: ada.people[real_id] is not before)
    print(f"4. frames of {size:3} bytes: text, publications, HAVE, WANT, PRUNE and SEEK work through a device that passes them on")


def main() -> None:
    check_vectors()
    for size in (512, 185, 20):
        check_listening(size)
        check_talking(size, we_start=True)
        check_talking(size, we_start=False)
        check_relay(size)
    print("the document and the library agree")


if __name__ == "__main__":
    main()
