"""Thin, synchronous wrapper around the C core. Most programs want Messenger instead."""
from __future__ import annotations

import enum
import os
import time
from dataclasses import dataclass
from pathlib import Path

from ._core import ffi, lib

SERVICE_UUID = "deea7eb2-d4b1-4386-bfd9-ff5f948ebb5b"
RX_UUID = "d69cb6c8-0f90-4021-8ccb-ffe38e88db42"
TX_UUID = "7081a1ba-c1a4-4695-9877-924f7222f23b"
MAX_LINKS = lib.BTM_MAX_LINKS
REASONS = ["", "rejected", "cancelled", "timeout", "peer restarted", "busy", "unreadable"]
# Milliseconds have to go on while the computer sleeps, so that the core notices the pause.
_CLOCK = getattr(time, "CLOCK_BOOTTIME", getattr(time, "CLOCK_MONOTONIC", None))


class Kind(enum.IntEnum):
    TEXT = 1
    IMAGE = 2
    VIDEO = 3
    AUDIO = 4
    FILE = 5
    DATA = 6


class CoreError(Exception):
    TEXT = {-1: "invalid argument", -2: "too much is waiting already, try again shortly", -3: "too big", -4: "not found",
            -5: "encryption is being set up, try again shortly"}

    def __init__(self, code: int):
        super().__init__(self.TEXT.get(code, f"error {code}"))
        self.code = code


def check(code: int) -> None:
    if code:
        raise CoreError(code)


def topic_matches(pattern: str, topic: str) -> bool:
    return bool(lib.btm_topic_match(pattern.encode(), topic.encode()))


def raw_id(peer_id: str):
    out = ffi.new("btm_id *")
    check(lib.btm_id_parse(peer_id.encode(), out))
    return out


def hex_id(raw) -> str:
    return bytes(ffi.buffer(raw.b, 16)).hex()


@dataclass(frozen=True)
class Identity:
    """The private identity of this device: 32 random bytes. Keep them secret."""

    seed: bytes

    def __post_init__(self):
        if len(self.seed) != 32:
            raise ValueError("an identity seed has 32 bytes")

    def __repr__(self) -> str:
        return f"Identity({self.id})"

    @property
    def id(self) -> str:
        out = ffi.new("btm_id *")
        lib.btm_id_from_seed(self.seed, out)
        return hex_id(out[0])

    @classmethod
    def new(cls) -> Identity:
        return cls(os.urandom(32))

    @classmethod
    def load(cls, path: str | Path | None = None) -> Identity:
        """Read the identity file, creating it (readable only by you) on first use."""
        p = Path(path) if path else Path.home() / ".config" / "bluetooth-messaging" / "identity"
        try:
            return cls(p.read_bytes())
        except FileNotFoundError:
            p.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            me = cls.new()
            with os.fdopen(os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f:
                f.write(me.seed)
            return me


@ffi.def_extern()
def py_random(_user, buf, n):
    ffi.memmove(buf, os.urandom(n), n)


@ffi.def_extern()
def py_now(_user):
    return (time.monotonic_ns() if _CLOCK is None else time.clock_gettime_ns(_CLOCK)) // 1_000_000 & 0xFFFFFFFF


_STORED = (lib.BTM_EV_MESSAGE, lib.BTM_EV_OFFER, lib.BTM_EV_CHUNK, lib.BTM_EV_RECEIVED)


@ffi.def_extern()
def py_event(user, ev):
    node = ffi.from_handle(user)
    e = ev[0]
    # Copy everything: the pointers die with this call. Events are handled after the core returns,
    # except that received data is stored right now: the sender's "delivered" depends on it.
    event = {
        "type": e.type, "peer": hex_id(e.peer), "link": e.link, "xfer": e.xfer, "kind": e.kind, "hops": e.hops,
        "reason": REASONS[e.reason] if e.reason < len(REASONS) else str(e.reason), "outgoing": bool(e.outgoing),
        "accepted": bool(e.accepted), "encrypted": bool(e.encrypted), "caps": e.caps, "size": e.size, "offset": e.offset,
        "data": bytes(ffi.buffer(e.data, e.len)) if e.len else b"",
        "name": ffi.string(e.name).decode("utf-8", "replace"), "mime": ffi.string(e.mime).decode("utf-8", "replace"),
        "topic": ffi.string(e.topic).decode("utf-8", "replace"), "version": e.version, "urgent": bool(e.urgent), "time": e.time,
        "key": bytes(ffi.buffer(e.channel_key, 32)) if e.channel_key else None,
    }
    if e.type in _STORED:
        try:
            node.store(event)
        except Exception as err:  # most likely the disk is full
            event["error"] = str(err) or type(err).__name__
            if e.type == lib.BTM_EV_MESSAGE:
                lib.btm_reject(node.n, ffi.addressof(e, "peer"), e.xfer)
            else:
                lib.btm_cancel(node.n, ffi.addressof(e, "peer"), e.xfer, 0)
    node.pending.append(event)


@ffi.def_extern(error=-1)
def py_read(user, xfer, offset, buf, n):
    data = ffi.from_handle(user).read(xfer, offset, n)
    if data is None or len(data) != n:
        return -1
    ffi.memmove(buf, data, n)
    return 0


class Node:
    def __init__(self, identity: Identity, name: str, *, relay=True, media=True, sensor=False, dials=False, ttl=0, announce=30.0,
                 timeout=120.0, auto_accept=64 << 20, read=lambda xfer, offset, n: None, store=lambda event: None):
        self.pending: list[dict] = []
        self.read = read
        self.store = store  # called inside the core: must not call back into it; an exception refuses the data
        self._handle = ffi.new_handle(self)
        self._mem = ffi.new("uint64_t[]", lib.btm_node_size() // 8 + 1)
        self.n = ffi.cast("btm_node *", self._mem)
        self._frame = ffi.new("uint8_t[]", lib.BTM_FRAME_MAX)
        c = ffi.new("btm_config *")
        c.host.user, c.host.random, c.host.now = self._handle, lib.py_random, lib.py_now
        c.host.on_event, c.host.read = lib.py_event, lib.py_read
        ffi.memmove(c.seed, identity.seed, 32)
        cname = ffi.new("char[]", name.encode())
        c.name, c.ttl, c.auto_accept = cname, ttl, auto_accept
        c.caps = relay * 1 | media * 2 | sensor * 4 | dials * 8
        c.announce_ms, c.timeout_ms = int(announce * 1000), int(timeout * 1000)
        c.unix_time = int(time.time()) if time.time() > 1.7e9 else 0  # before 2024: this computer does not know the time
        check(lib.btm_init(self.n, c))
        ffi.memmove(c.seed, bytes(32), 32)
        self.id = identity.id

    def link_up(self, link: int, initiator: bool, mtu: int) -> None:
        check(lib.btm_link_up(self.n, link, initiator, mtu))

    def link_down(self, link: int) -> None:
        lib.btm_link_down(self.n, link)

    def link_rx(self, link: int, data: bytes) -> None:
        lib.btm_link_rx(self.n, link, data, len(data))

    def link_next(self, link: int) -> bytes | None:
        n = lib.btm_link_next(self.n, link, self._frame)
        return bytes(ffi.buffer(self._frame, n)) if n else None

    def link_pending(self, link: int) -> bool:
        return bool(lib.btm_link_pending(self.n, link))

    def link_peer(self, link: int) -> str | None:
        out = ffi.new("btm_id *")
        return None if lib.btm_link_peer(self.n, link, out) else hex_id(out[0])

    def tick(self) -> float:
        return lib.btm_tick(self.n) / 1000

    def send(self, to: str, kind: int, mime: str, name: str, size: int, timeout: float | None) -> int:
        x = ffi.new("uint32_t *")
        check(lib.btm_send(self.n, raw_id(to), kind, mime.encode(), name.encode(), ffi.NULL, size, int((timeout or 0) * 1000), x))
        return x[0]

    def accept(self, sender: str, xfer: int) -> None:
        check(lib.btm_accept(self.n, raw_id(sender), xfer))

    def reject(self, sender: str, xfer: int) -> None:
        check(lib.btm_reject(self.n, raw_id(sender), xfer))

    def cancel(self, peer: str, xfer: int, outgoing: bool) -> None:
        check(lib.btm_cancel(self.n, raw_id(peer), xfer, outgoing))

    def datagram(self, to: str, data: bytes, bulk: bool = False) -> None:
        check(lib.btm_datagram(self.n, raw_id(to), data, len(data), bulk))

    def link_info(self, link: int) -> dict | None:
        i = ffi.new("btm_link_info *")
        if lib.btm_link_get(self.n, link, i):
            return None
        return {"peer": hex_id(i.peer) if i.known else None, "initiator": bool(i.initiator), "spare": bool(i.spare), "doubt": i.doubt,
                "mtu": i.mtu, "age": i.age_ms / 1000, "heard": i.heard_ms / 1000, "waiting": i.waiting}

    def publish(self, topic: str, data: bytes, key: bytes | None, urgent: bool = False) -> int:
        """Returns on how many links it was sent."""
        if key is not None and len(key) != 32:
            raise ValueError("a channel key has 32 bytes")
        n = lib.btm_publish_flags(self.n, topic.encode(), data, len(data), key if key else ffi.NULL, lib.BTM_URGENT if urgent else 0)
        if n < 0:
            check(n)
        return n

    def subscribe(self, pattern: str) -> None:
        check(lib.btm_subscribe(self.n, pattern.encode()))

    def unsubscribe(self, pattern: str) -> None:
        check(lib.btm_unsubscribe(self.n, pattern.encode()))

    def add_channel(self, key: bytes) -> None:
        if len(key) != 32:
            raise ValueError("a channel key has 32 bytes")
        check(lib.btm_add_channel(self.n, key))

    def remove_channel(self, key: bytes) -> None:
        if len(key) != 32:
            raise ValueError("a channel key has 32 bytes")
        check(lib.btm_remove_channel(self.n, key))

    def neighbors(self, peer: str | None = None) -> list[str]:
        out = ffi.new("btm_id[]", 16)
        n = lib.btm_neighbors(self.n, raw_id(peer) if peer else ffi.NULL, out, 16)
        return [hex_id(out[i]) for i in range(n)]

    def stats(self) -> dict[str, int]:
        s = ffi.new("btm_stats *")
        lib.btm_get_stats(self.n, s)
        return {f: getattr(s, f) for f, _ in ffi.typeof("btm_stats").fields}
