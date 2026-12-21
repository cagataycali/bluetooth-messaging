from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Peer:
    id: str  # 32 hex digits, derived from the peer's public keys
    name: str
    hops: int  # devices in between; 0 means direct Bluetooth range
    relay: bool = False
    media: bool = False
    sensor: bool = False


class Event:
    """Base class of everything yielded by Messenger.events()."""


@dataclass(frozen=True)
class BluetoothState(Event):
    state: str  # "on", "off", "unauthorized", "unsupported"


@dataclass(frozen=True)
class OtherVersion(Event):
    """A device is near that we cannot talk to until one of the two is updated."""
    version: int  # of its wire format: 1 is release 0.1, 2 is release 0.2


@dataclass(frozen=True)
class PeerUp(Event):
    peer: Peer


@dataclass(frozen=True)
class PeerUpdated(Event):
    peer: Peer


@dataclass(frozen=True)
class PeerDown(Event):
    peer_id: str


@dataclass(frozen=True)
class Secured(Event):
    peer_id: str


@dataclass(frozen=True)
class Message(Event):
    sender: str
    transfer: int
    kind: int
    mime: str
    name: str  # chosen by the sender: never use it as a path
    size: int
    data: bytes | None  # for text and data; None if it was stored as a file
    path: Path | None

    @property
    def text(self) -> str | None:
        return self.data.decode("utf-8", "replace") if self.kind == 1 and self.data is not None else None


@dataclass(frozen=True)
class Offer(Event):
    sender: str
    transfer: int
    kind: int
    mime: str
    name: str
    size: int
    accepted: bool  # False: call accept() or reject()


@dataclass(frozen=True)
class Progress(Event):
    peer_id: str
    transfer: int
    done: int
    size: int
    outgoing: bool


@dataclass(frozen=True)
class Delivered(Event):
    peer_id: str
    transfer: int


@dataclass(frozen=True)
class Failed(Event):
    peer_id: str
    transfer: int
    reason: str
    outgoing: bool


@dataclass(frozen=True)
class Published(Event):
    sender: str
    sender_name: str  # empty if we have not met the sender
    topic: str
    data: bytes
    encrypted: bool
    key: bytes | None = None  # the channel key that opened it: whoever sent it holds this key
    urgent: bool = False
    time: int = 0  # seconds since 1970 when it was sent, by the sender's clock; 0 if it has none


@dataclass(frozen=True)
class PassedOn(Event):
    """One more neighbour has got a publication of ours that had to wait for it, see Messenger.publish()."""
    publication: int  # Messenger.last_publication right after publish()
    neighbors: int  # that have it by now
    peer_id: str


@dataclass(frozen=True)
class Datagram(Event):
    sender: str
    data: bytes
