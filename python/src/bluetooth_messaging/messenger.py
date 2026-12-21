from __future__ import annotations

import asyncio
import mimetypes
import os
import sys
import tempfile
import time
import uuid
from collections.abc import AsyncIterator
from pathlib import Path
from typing import Protocol

from ._core import lib
from .events import (BluetoothState, Datagram, Delivered, Event, Failed, Message, Offer, OtherVersion, PassedOn, Peer, PeerDown,
                     PeerUp, PeerUpdated, Progress, Published, Secured)
from .node import MAX_LINKS, CoreError, Identity, Kind, Node


class TransferFailed(Exception):
    """The message was not delivered; str() gives the reason."""


class Transport(Protocol):
    async def start(self, host: Messenger) -> None: ...
    async def stop(self) -> None: ...
    def flush(self, link: int) -> None: ...  # send host.next_frame(link) while the link takes more
    def close(self, link: int) -> None: ...  # the mesh has a better link to the same peer
    def identified(self, link: int, peer_id: str) -> None: ...


def default_transport(**options) -> Transport:
    """The Bluetooth transport for this system. Options: central=False or peripheral=False turn a role off."""
    if sys.platform == "darwin":
        from .corebluetooth import CoreBluetoothTransport
        return CoreBluetoothTransport(**options)
    if sys.platform == "linux":
        from .bluez import BlueZTransport
        return BlueZTransport(**options)
    raise NotImplementedError(f"no Bluetooth transport for {sys.platform} yet; pass your own with transport=")


class _Incoming:
    def __init__(self, path: Path | None, size: int):
        self.path, self.got = path, 0
        self.data = None if path else bytearray(size)
        self.file = open(path, "wb") if path else None

    def write(self, offset: int, chunk: bytes) -> None:
        if self.file:
            self.file.seek(offset)
            self.file.write(chunk)
        else:
            self.data[offset:offset + len(chunk)] = chunk
        self.got += len(chunk)

    def discard(self) -> None:
        if self.file:
            try:
                self.file.close()
            except OSError:
                pass  # it is going away anyway
            self.path.unlink(missing_ok=True)


class Messenger:
    """Send messages, files and published data to nearby devices over a Bluetooth mesh.

        async with Messenger("thor") as mesh:
            async for event in mesh.events():
                if isinstance(event, Message):
                    await mesh.send(event.sender, "got it")

    Use it from one asyncio event loop.

    wide: what happens to a private message that gets no answer. False: it is repeated on the usual way and over
    one other neighbour, the next one each time. True: over all neighbours at once, which finds a way around broken or
    hostile devices more often and sooner, but shows all of them who writes to whom (not what). It can be
    changed at any time with the attribute of the same name.
    """

    def __init__(self, name: str, *, identity: Identity | None = None, transport: Transport | None = None,
                 downloads: str | Path | None = None, wide: bool = False, **options):
        self.identity = identity or Identity.load()
        self.id = self.identity.id
        self.name = name
        self.peers: dict[str, Peer] = {}
        self.links: set[int] = set()
        self._transport = transport or default_transport()
        self._downloads = Path(downloads) if downloads else Path(tempfile.gettempdir()) / "bluetooth-messaging"
        options.setdefault("dials", getattr(self._transport, "dials", False))
        self._node = Node(self.identity, name, read=self._read, store=self._store, **options)
        self.wide = wide
        self._frames: dict[int, list] = {}  # per link: frames in, frames out, time of the last of each
        self._sources: dict[int, bytes | int] = {}
        self._waiters: dict[int, tuple[str, asyncio.Future]] = {}
        self._incoming: dict[tuple[str, int], _Incoming] = {}
        self._queues: set[asyncio.Queue] = set()
        self._timer: asyncio.TimerHandle | None = None
        self._driving = False
        self._again = False
        self._loop: asyncio.AbstractEventLoop | None = None

    @property
    def wide(self) -> bool:
        """Repeat unanswered private messages over all neighbours at once, see Messenger."""
        return self._wide

    @wide.setter
    def wide(self, on: bool) -> None:
        self._wide = bool(on)
        lib.btm_set_wide(self._node.n, self._wide)

    async def __aenter__(self) -> Messenger:
        await self.start()
        return self

    async def __aexit__(self, *exc) -> None:
        await self.stop()

    async def start(self) -> None:
        self._loop = asyncio.get_running_loop()
        self._downloads.mkdir(parents=True, exist_ok=True)
        await self._transport.start(self)
        self._drive()

    async def stop(self) -> None:
        """End all transfers. A later start must not send a file reported as stopped."""
        if self._timer:
            self._timer.cancel()
            self._timer = None
        self._loop = None
        try:
            await self._transport.stop()
        finally:
            for link in list(self.links):
                self.link_down(link)
            self._drain()
            for x, (peer, _) in list(self._waiters.items()):
                self._node.cancel(peer, x, True)
                self._finish(x, TransferFailed("stopped"))
            for peer, x in list(self._incoming):
                self._node.cancel(peer, x, False)
                self._incoming.pop((peer, x)).discard()

    # ---- Sending ----

    async def send(self, to: str, content: str | bytes | bytearray | memoryview | os.PathLike, *, kind: Kind | None = None, mime: str = "",
                   name: str = "", timeout: float | None = None) -> None:
        """Send text, bytes or a file, encrypted end to end. Returns once the recipient's device has
        confirmed all of it; raises TransferFailed otherwise. An absent peer is waited for until the timeout."""
        await self.post(to, content, kind=kind, mime=mime, name=name, timeout=timeout)[1]

    def post(self, to: str, content: str | bytes | bytearray | memoryview | os.PathLike, *, kind: Kind | None = None, mime: str = "",
             name: str = "", timeout: float | None = None) -> tuple[int, asyncio.Future]:
        """Like send, but returns the transfer number and a future immediately."""
        if self._loop is None:
            raise RuntimeError("the messenger is not running")
        if isinstance(content, str):
            source = content.encode()
            size, kind, mime = len(source), kind or Kind.TEXT, mime or "text/plain"
        elif isinstance(content, (bytes, bytearray, memoryview)):
            source = bytes(content)
            size, kind = len(source), kind or Kind.DATA
        else:
            path = Path(content)
            mime = mime or mimetypes.guess_type(path.name)[0] or "application/octet-stream"
            kind = kind or {"image": Kind.IMAGE, "video": Kind.VIDEO, "audio": Kind.AUDIO}.get(mime.split("/")[0], Kind.FILE)
            name, size = name or path.name, path.stat().st_size
            source = os.open(path, os.O_RDONLY)
        try:
            x = self._node.send(to, kind, mime, name, size, timeout)
        except Exception:
            if isinstance(source, int):
                os.close(source)
            raise
        self._sources[x] = source
        future = self._loop.create_future()
        self._waiters[x] = (to, future)
        future.add_done_callback(lambda f: f.cancelled() or f.exception())  # nobody has to await it
        self._drive()
        return x, future

    def cancel(self, peer_id: str, transfer: int, *, outgoing: bool = True) -> None:
        self._node.cancel(peer_id, transfer, outgoing)
        if outgoing:
            self._finish(transfer, TransferFailed("cancelled"))
        elif i := self._incoming.pop((peer_id, transfer), None):
            i.discard()
        self._drive()

    def accept(self, offer: Offer) -> None:
        self._node.accept(offer.sender, offer.transfer)
        self._drive()

    def reject(self, offer: Offer) -> None:
        self._node.reject(offer.sender, offer.transfer)
        if i := self._incoming.pop((offer.sender, offer.transfer), None):
            i.discard()
        self._drive()

    def datagram(self, to: str, data: bytes) -> None:
        """One small encrypted packet that is not retransmitted."""
        try:
            self._node.datagram(to, data)
        finally:
            self._drive()

    def publish(self, topic: str, data: str | bytes, *, key: bytes | None = None, urgent: bool = False) -> int:
        """Publish up to 320 bytes to everyone in the mesh. Signed; readable by all unless a key is given.

        Returns to how many neighbours it was handed. Only those count that have shown who they are and that they
        can read it. Others get it as soon as they do within the next minute, and then a PassedOn event brings the
        new number. urgent is for calls for help: they overtake everything else, up to 240 bytes, three at
        once and then one every 20 seconds. Raises CoreError if all queues are full (an urgent one waits instead)."""
        dropped = self._node.stats()["dropped_queue"]
        n = self._node.publish(topic, data.encode() if isinstance(data, str) else data, key, urgent)
        full = self._node.stats()["dropped_queue"] > dropped
        self._drive()
        if not n and full and not urgent:
            raise CoreError(lib.BTM_ERR_FULL)
        return n

    @property
    def last_publication(self) -> int:
        """The number of our newest publication, to recognise it in PassedOn events."""
        return lib.btm_publication(self._node.n)

    def subscribe(self, pattern: str) -> None:
        """Receive Published events for matching topics: * is one level, ** any number of levels."""
        self._node.subscribe(pattern)

    def unsubscribe(self, pattern: str) -> None:
        self._node.unsubscribe(pattern)

    def add_channel(self, key: bytes) -> None:
        """Read what is published with this 32-byte key."""
        self._node.add_channel(key)

    def remove_channel(self, key: bytes) -> None:
        self._node.remove_channel(key)

    def neighbors(self, peer_id: str | None = None) -> list[str]:
        """Who a peer (default: this device) is directly connected to. With peers, the map of the network."""
        return self._node.neighbors(peer_id)

    def stats(self) -> dict[str, int]:
        return self._node.stats()

    def describe_links(self) -> list[str]:
        """One line for each Bluetooth connection, to find out why something does not arrive."""
        lines, now = [], time.monotonic()
        for link in sorted(self.links):
            if not (i := self._node.link_info(link)):
                continue
            fin, fout, tin, tout = self._frames[link]
            who = "unknown" if not i["peer"] else self.peers[i["peer"]].name if i["peer"] in self.peers else i["peer"][:8]
            state = "spare" if i["spare"] else "no answer" if i["doubt"] >= 10 else f"asked {i['doubt']} times" if i["doubt"] else "in use"
            extra = getattr(self._transport, "describe", lambda _: "")(link)
            lines.append(f"link {link} {'we connected' if i['initiator'] else 'they connected'}, {who}, {state}, mtu {i['mtu']}: "
                         f"in {fin}{f' ({now - tin:.0f} s ago)' if fin else ''}, out {fout}{f' ({now - tout:.0f} s ago)' if fout else ''}, "
                         f"waiting {i['waiting']} bytes" + (f", {extra}" if extra else ""))
        return lines

    async def events(self) -> AsyncIterator[Event]:
        """Everything that happens from now on, starting with the peers already known."""
        q: asyncio.Queue = asyncio.Queue()
        for p in self.peers.values():
            q.put_nowait(PeerUp(p))
        self._queues.add(q)
        try:
            while True:
                yield await q.get()
        finally:
            self._queues.discard(q)

    async def wait_for_peer(self, name_or_id: str, timeout: float | None = None) -> Peer:
        """Wait until a peer with this exact name, or this ID or ID prefix (8+ digits), is in range."""
        def match(p: Peer) -> bool:
            return p.name == name_or_id or (len(name_or_id) >= 8 and p.id.startswith(name_or_id.lower()))

        async def wait() -> Peer:
            async for e in self.events():
                if isinstance(e, (PeerUp, PeerUpdated)) and match(e.peer):
                    return e.peer
            raise AssertionError("unreachable")

        try:
            return await asyncio.wait_for(wait(), timeout)
        except asyncio.TimeoutError:  # its own class before Python 3.11
            raise TimeoutError(f"{name_or_id} did not come into range") from None

    # ---- Called by transports, on the event loop ----

    def link_up(self, *, initiator: bool, mtu: int = 0) -> int | None:
        link = next((i for i in range(MAX_LINKS) if i not in self.links), None)
        if link is None or self._loop is None:
            return None
        self._node.link_up(link, initiator, mtu)
        self.links.add(link)
        self._frames[link] = [0, 0, 0.0, 0.0]
        self._loop.call_soon(self._drive)
        return link

    def link_down(self, link: int) -> None:
        if link in self.links:
            self.links.discard(link)
            self._node.link_down(link)
            self._drive()

    def received(self, link: int, frame: bytes) -> None:
        if link in self.links:
            self._frames[link][0] += 1
            self._frames[link][2] = time.monotonic()
            self._node.link_rx(link, frame)
            self._drive()

    def next_frame(self, link: int) -> bytes | None:
        frame = self._node.link_next(link) if link in self.links else None
        if frame is not None:
            self._frames[link][1] += 1
            self._frames[link][3] = time.monotonic()
        return frame

    def is_linked(self, peer_id_or_prefix: str = "", ignore: int | None = None) -> bool:
        """Is there a connection to this peer, or to anybody who has shown that he speaks our version?"""
        return any((p := self._node.link_peer(i)) and p.startswith(peer_id_or_prefix) for i in self.links if i != ignore)

    def bluetooth(self, state: str) -> None:
        self._emit(BluetoothState(state))

    # ---- Engine ----

    def _drive(self) -> None:
        """Run timers, hand out events and push out everything that is waiting."""
        if self._loop is None:
            return
        if self._driving:
            self._again = True
            return
        self._driving = True
        try:
            while True:
                self._again = False
                wait = self._node.tick()
                self._drain()
                for link in list(self.links):
                    if self._node.link_pending(link):
                        self._transport.flush(link)
                self._drain()
                if not self._again:
                    break
        finally:
            self._driving = False
        if self._timer:
            self._timer.cancel()
        self._timer = self._loop.call_later(wait, self._drive)

    def _read(self, x: int, offset: int, n: int) -> bytes | None:
        s = self._sources.get(x)
        return os.pread(s, n, offset) if isinstance(s, int) else s[offset:offset + n] if s is not None else None

    def _store(self, e: dict) -> None:
        """Put received data where it belongs. This runs inside the core, which confirms the message to the
        sender only if no exception comes out of here."""
        t, key = e["type"], (e["peer"], e["xfer"])
        in_memory = e["kind"] in (Kind.TEXT, Kind.DATA)  # media is always handed over as a file
        if t == lib.BTM_EV_MESSAGE:
            if not in_memory:
                e["path"] = self._new_file(e["name"])
                try:
                    e["path"].write_bytes(e["data"])
                except OSError:
                    e["path"].unlink(missing_ok=True)
                    raise
                e["data"] = None
        elif t == lib.BTM_EV_OFFER:
            in_memory = in_memory and e["size"] <= 4 << 20
            self._incoming[key] = _Incoming(None if in_memory else self._new_file(e["name"]), e["size"])
        elif i := self._incoming.get(key):
            if t == lib.BTM_EV_CHUNK:
                i.write(e["offset"], e["data"])
                e["got"] = i.got
            else:
                if i.file:
                    i.file.close()  # writes what is still buffered, so this can fail too
                del self._incoming[key]
                e["path"], e["data"] = i.path, None if i.path else bytes(i.data)
        else:
            raise LookupError("nobody waits for this transfer")

    def _finish(self, x: int, error: Exception | None) -> None:
        s = self._sources.pop(x, None)
        if isinstance(s, int):
            os.close(s)
        pending = self._waiters.pop(x, None)
        if pending and not pending[1].done():
            _, f = pending
            f.set_exception(error) if error else f.set_result(None)

    def _emit(self, e: Event) -> None:
        for q in self._queues:
            q.put_nowait(e)

    def _drain(self) -> None:
        while self._node.pending:
            batch, self._node.pending = self._node.pending, []
            for e in batch:
                self._handle(e)

    def _handle(self, e: dict) -> None:
        t, peer, x = e["type"], e["peer"], e["xfer"]
        key = (peer, x)
        if t in (lib.BTM_EV_PEER_UP, lib.BTM_EV_PEER_UPDATE):
            c = e["caps"]
            p = self.peers[peer] = Peer(peer, e["name"], e["hops"], bool(c & 1), bool(c & 2), bool(c & 4))
            self._emit(PeerUp(p) if t == lib.BTM_EV_PEER_UP else PeerUpdated(p))
        elif t == lib.BTM_EV_PEER_DOWN:
            self.peers.pop(peer, None)
            self._emit(PeerDown(peer))
        elif t == lib.BTM_EV_SESSION:
            self._emit(Secured(peer))
        elif "error" in e:
            if i := self._incoming.pop(key, None):
                i.discard()
            self._emit(Failed(peer, x, e["error"], False))
        elif t in (lib.BTM_EV_MESSAGE, lib.BTM_EV_RECEIVED):
            self._emit(Message(peer, x, e["kind"], e["mime"], e["name"], e["size"], e["data"], e.get("path")))
        elif t == lib.BTM_EV_OFFER:
            self._emit(Offer(peer, x, e["kind"], e["mime"], e["name"], e["size"], e["accepted"]))
        elif t == lib.BTM_EV_CHUNK:
            self._emit(Progress(peer, x, e["got"], e["size"], False))
        elif t == lib.BTM_EV_PROGRESS:
            self._emit(Progress(peer, x, e["offset"], e["size"], True))
        elif t == lib.BTM_EV_DELIVERED:
            self._finish(x, None)
            self._emit(Delivered(peer, x))
        elif t == lib.BTM_EV_FAILED:
            if e["outgoing"]:
                self._finish(x, TransferFailed(e["reason"]))
            elif i := self._incoming.pop(key, None):
                i.discard()
            self._emit(Failed(peer, x, e["reason"], e["outgoing"]))
        elif t == lib.BTM_EV_PUBLISH:
            self._emit(Published(peer, e["name"], e["topic"], e["data"], e["encrypted"], e["key"], e["urgent"], e["time"]))
        elif t == lib.BTM_EV_DATAGRAM:
            self._emit(Datagram(peer, e["data"]))
        elif t == lib.BTM_EV_LINK_PEER:
            self._transport.identified(e["link"], peer)
        elif t == lib.BTM_EV_PASSED:
            self._emit(PassedOn(x, e["offset"], peer))
        elif t == lib.BTM_EV_LINK_VERSION:
            self._emit(OtherVersion(e["version"]))
        elif t == lib.BTM_EV_LINK_CLOSE:
            self._transport.close(e["link"])

    def _new_file(self, name: str) -> Path:
        """A fresh path. Only the extension of the sender's (untrusted) file name is kept."""
        ext = "".join(c for c in Path(name).suffix[1:9] if c.isalnum())
        return self._downloads / (uuid.uuid4().hex + ("." + ext if ext else ""))
