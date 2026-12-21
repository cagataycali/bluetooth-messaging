import array
import asyncio
from contextlib import AsyncExitStack
import os
import time

import pytest

from bluetooth_messaging import (CoreError, Failed, Identity, Kind, Message, Messenger, Offer, OtherVersion, PassedOn, PeerUp, Published,
                                 TransferFailed, topic_matches)
from bluetooth_messaging.loopback import LoopbackTransport
from bluetooth_messaging.node import MAX_LINKS


def make(name, tmp_path, **kw):
    return Messenger(name, identity=Identity.new(), transport=LoopbackTransport(), downloads=tmp_path, **kw)


async def first(mesh, kind):
    async for e in mesh.events():
        if isinstance(e, kind):
            return e


def run(coro):
    return asyncio.run(asyncio.wait_for(coro, 30))


def test_text_and_file_through_a_relay(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("r", tmp_path) as r, make("b", tmp_path) as b:
            LoopbackTransport.connect(a._transport, r._transport)
            LoopbackTransport.connect(r._transport, b._transport)
            got = asyncio.create_task(first(b, Message))
            await asyncio.sleep(0)
            await a.send(b.id, "héllo 👋")
            m = await got
            assert m.text == "héllo 👋" and m.sender == a.id
            assert a.peers[b.id].hops == 1 and r.stats()["forwarded"] > 0
            blob = os.urandom(300_001)
            (tmp_path / "x.jpg").write_bytes(blob)
            got = asyncio.create_task(first(b, Message))
            await asyncio.sleep(0)
            await a.send(b.id, tmp_path / "x.jpg")
            m = await got
            assert m.path.read_bytes() == blob and m.kind == Kind.IMAGE and m.name == "x.jpg" and m.mime == "image/jpeg"
    run(go())


def test_restart_does_not_send_stopped_file_and_typed_views_use_bytes(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path) as b:
            path = tmp_path / "queued.txt"
            path.write_bytes(b"not for later")
            x, stopped = a.post(b.id, path)
            fd = a._sources[x]
            await a.stop()
            with pytest.raises(TransferFailed, match="stopped"):
                await stopped
            with pytest.raises(OSError):
                os.fstat(fd)
            assert not a._sources and not a._waiters
            await a.start()
            view = memoryview(array.array("I", [1, 2, 3, 4]))
            got = asyncio.create_task(first(b, Message))
            await asyncio.sleep(0)
            LoopbackTransport.connect(a._transport, b._transport)
            await a.send(b.id, view)
            m = await got
            assert m.data == bytes(view) and m.size == view.nbytes
            assert list(tmp_path.iterdir()) == [path]
    run(go())


def test_stop_discards_partial_downloads(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path, auto_accept=10) as b:
            LoopbackTransport.connect(a._transport, b._transport)
            offer = asyncio.create_task(first(b, Offer))
            await asyncio.sleep(0)
            a.post(b.id, bytes(5000), kind=Kind.FILE)
            x = (await offer).transfer
            partial = b._incoming[a.id, x]
            assert partial.path.exists()
            await b.stop()
            assert partial.file.closed and not partial.path.exists() and not b._incoming
    run(go())


def test_loopback_capacity_and_slot_reuse(tmp_path):
    async def go():
        async with AsyncExitStack() as stack:
            hub, *leaves, extra = [await stack.enter_async_context(make(str(i), tmp_path))
                                   for i in range(MAX_LINKS + 2)]
            for leaf in leaves:
                LoopbackTransport.connect(hub._transport, leaf._transport)
            for a, b in [(hub, extra), (extra, hub)]:
                LoopbackTransport.connect(a._transport, b._transport)
                assert len(hub.links) == MAX_LINKS and not extra.links and not extra._transport.far
            await leaves[0].stop()
            assert len(hub.links) == MAX_LINKS - 1
            LoopbackTransport.connect(extra._transport, hub._transport)
            await extra.send(hub.id, "connected", timeout=5)
            assert len(hub.links) == MAX_LINKS and len(extra.links) == 1
    run(go())


def test_reject_and_timeout(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path, auto_accept=10) as b:
            LoopbackTransport.connect(a._transport, b._transport)
            offer = asyncio.create_task(first(b, Offer))
            await asyncio.sleep(0)
            sending = asyncio.create_task(a.send(b.id, bytes(5000)))
            o = await offer
            assert not o.accepted and o.size == 5000
            b.reject(o)
            with pytest.raises(TransferFailed, match="rejected"):
                await sending
            with pytest.raises(TransferFailed, match="timeout"):
                await a.send(Identity.new().id, "nobody", timeout=0.3)
    run(go())


def test_waiting_for_somebody_who_never_comes_ends(tmp_path):
    async def go():
        async with make("a", tmp_path) as a:
            with pytest.raises(TimeoutError):
                await a.wait_for_peer("b", .2)
    run(go())


def test_publish(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path) as b, make("c", tmp_path) as c:
            LoopbackTransport.connect(a._transport, b._transport)
            LoopbackTransport.connect(a._transport, c._transport)
            key = os.urandom(32)
            b.add_channel(key)
            for m in (b, c):
                m.subscribe("lab/**")
            pb, pc = asyncio.create_task(first(b, Published)), asyncio.create_task(first(c, Published))
            await b.wait_for_peer("a", 5), await c.wait_for_peer("a", 5)
            a.publish("lab/secret", "x", key=key)
            e = await pb
            assert (e.topic, e.data, e.encrypted, e.sender_name) == ("lab/secret", b"x", True, "a")
            await asyncio.sleep(0.1)
            assert not pc.done()  # c does not hold the channel key
            a.publish("lab/open", b"y")
            assert (await pc).topic == "lab/open"
    run(go())


def test_identity(tmp_path):
    p = tmp_path / "d" / "identity"
    me = Identity.load(p)
    assert Identity.load(p) == me and len(me.id) == 32 and (p.stat().st_mode & 0o777) == 0o600
    assert me.seed.hex() not in repr(me)
    assert topic_matches("a/*/c", "a/b/c") and not topic_matches("a/*", "a/b/c")


@pytest.mark.skipif(os.geteuid() == 0, reason="root may write everywhere")
def test_delivered_means_stored(tmp_path, monkeypatch):
    """If the receiver cannot store something, both sides hear about it and the messenger goes on."""
    from bluetooth_messaging.messenger import _Incoming
    real, full = _Incoming.write, OSError(28, "No space left on device")

    async def go():
        box = tmp_path / "b"
        async with make("a", tmp_path) as a, make("b", box) as b:
            LoopbackTransport.connect(a._transport, b._transport)
            got = []

            async def read():
                async for e in b.events():
                    got.append(e)
            reader = asyncio.create_task(read())
            await a.send(b.id, "warm up")
            box.mkdir(exist_ok=True)
            box.chmod(0o500)  # nothing can be created here: the small image arrives in one piece
            with pytest.raises(TransferFailed):
                await asyncio.wait_for(a.send(b.id, b"x" * 100, kind=Kind.IMAGE), 5)
            with pytest.raises(TransferFailed):  # and this one is announced first
                await asyncio.wait_for(a.send(b.id, b"x" * 5000, kind=Kind.FILE), 5)
            box.chmod(0o700)

            def write(self, offset, chunk):
                if offset + len(chunk) == 5000:
                    raise full
                real(self, offset, chunk)
            monkeypatch.setattr(_Incoming, "write", write)
            with pytest.raises(TransferFailed):  # the very last piece does not fit
                await asyncio.wait_for(a.send(b.id, b"x" * 5000, kind=Kind.FILE), 5)
            monkeypatch.setattr(_Incoming, "write", real)

            class Full:  # what is buffered is written at the end, so closing can fail too
                def __init__(self, f): self.f = f
                def seek(self, n): self.f.seek(n)
                def write(self, d): self.f.write(d)
                def close(self): self.f.close(); raise full
            init = _Incoming.__init__

            def broken(self, path, size):
                init(self, path, size)
                self.file = Full(self.file)
            monkeypatch.setattr(_Incoming, "__init__", broken)
            with pytest.raises(TransferFailed):
                await asyncio.wait_for(a.send(b.id, b"x" * 5000, kind=Kind.FILE), 5)
            monkeypatch.setattr(_Incoming, "__init__", init)
            await asyncio.sleep(0.2)
            assert [type(e) for e in got if isinstance(e, (Message, Failed))] == [Message] + [Failed] * 4
            assert all(not e.outgoing and e.reason for e in got if isinstance(e, Failed))
            assert list(box.iterdir()) == []  # no pieces stay behind
            await asyncio.wait_for(a.send(b.id, b"y" * 5000, kind=Kind.FILE), 5)  # and then it works again
            await asyncio.sleep(0)
            assert got[-1].path.read_bytes() == b"y" * 5000
            reader.cancel()
    run(go())


def test_channel_keys(tmp_path):
    """A publication says with which key it was encrypted, so a member of one group cannot pose as another's."""
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path) as b:
            LoopbackTransport.connect(a._transport, b._transport)
            one, two = os.urandom(32), os.urandom(32)
            b.add_channel(one), b.add_channel(two)
            b.subscribe("group/*")
            await a.wait_for_peer("b", 5)
            assert a.publish("group/two", "from a member of one", key=one) == 1
            e = await first(b, Published)
            assert e.key == one and e.encrypted and not e.urgent and abs(e.time - time.time()) < 5
            assert a.publish("group/open", "help", urgent=True) == 1
            e = await first(b, Published)
            assert e.key is None and not e.encrypted and e.urgent
            b.remove_channel(one)
            a.publish("group/one", "nobody reads this", key=one)
            a.publish("group/two", "but this", key=two)
            assert (await first(b, Published)).data == b"but this"
            with pytest.raises(CoreError):
                b.remove_channel(one)
    run(go())


def test_publish_tells_where_it_went(tmp_path):
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path) as b:
            assert a.publish("t", "nobody is here") == 0
            LoopbackTransport.connect(a._transport, b._transport)
            await a.wait_for_peer("b", 5)
            a._transport.flush = lambda link: None  # Bluetooth takes nothing any more
            with pytest.raises(CoreError):  # at some point there is no room, and then we hear about it
                for _ in range(200):
                    assert a.publish("t", bytes(300)) == 1
            line, = a.describe_links()
            assert "we connected, b, in use" in line and "waiting" in line
    run(go())


def test_publish_counts_only_who_can_read_it(tmp_path):
    """The number is shown to people in danger: neither a silent link nor one to release 0.1 may count."""
    async def go():
        async with make("a", tmp_path) as a, make("b", tmp_path) as b, make("c", tmp_path) as c:
            old = a.link_up(initiator=True, mtu=512)
            assert a.publish("help", "x", urgent=True) == 0
            for _ in range(3):
                a.received(old, b"\xc0\x11" + os.urandom(200))
            assert a.publish("help", "x", urgent=True) == 0 and a.publish("t", "x") == 0
            b.subscribe("**")
            got, passed = asyncio.create_task(first(b, Published)), asyncio.create_task(first(a, PassedOn))
            await asyncio.sleep(0)
            LoopbackTransport.connect(a._transport, b._transport)
            assert a.publish("help", "now", urgent=True) == 0  # b has not shown itself yet
            number = a.last_publication
            e = await passed
            assert (e.publication, e.neighbors, e.peer_id) == (number, 1, b.id) and (await got).data == b"now"
            LoopbackTransport.connect(b._transport, c._transport)
            await a.wait_for_peer("c", 5)  # in the network, but not a neighbour
            assert len(a.peers) == 2 and a.publish("help", "again", urgent=True) == 1
    run(go())


@pytest.mark.parametrize("wide", [False, True])
def test_who_sees_the_addressee(tmp_path, wide):
    """a-b is a direct connection; b stops answering. Does the neighbour c learn that a writes to b?"""
    async def go():
        async with make("a", tmp_path, wide=wide) as a, make("b", tmp_path) as b, make("c", tmp_path) as c:
            assert a.wide is wide
            LoopbackTransport.connect(a._transport, b._transport)
            LoopbackTransport.connect(a._transport, c._transport)
            await a.wait_for_peer("b", 5), await a.wait_for_peer("c", 5)
            await a.send(b.id, "a session")
            seen, received = [], c.received
            c.received = lambda link, frame: (seen.append(bytes.fromhex(b.id) == frame[23:39]), received(link, frame))
            b.received = lambda link, frame: None
            with pytest.raises(TransferFailed, match="timeout"):
                await a.send(b.id, "hello", timeout=4)
            assert any(seen) is wide
            a.wide = not wide
            assert a.wide is not wide
    run(go())


def test_device_with_another_version(tmp_path):
    async def go():
        async with make("a", tmp_path) as a:
            seen = asyncio.create_task(first(a, OtherVersion))
            await asyncio.sleep(0)
            link = a.link_up(initiator=True, mtu=512)
            for _ in range(3):
                a.received(link, b"\xc0\x11" + os.urandom(200))
            assert (await seen).version == 1 and not a.peers
    run(go())
