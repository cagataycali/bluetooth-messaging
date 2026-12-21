"""The macOS transport with an imitation of CoreBluetooth: no radio, no permission needed."""
import asyncio
import os
import sys
import time
import uuid

import pytest

if sys.platform != "darwin":
    pytest.skip("macOS only", allow_module_level=True)

from libdispatch import DISPATCH_QUEUE_SERIAL, dispatch_async, dispatch_queue_create, dispatch_sync

from bluetooth_messaging import Identity, Message, Messenger
from bluetooth_messaging import corebluetooth as cb


class Thing:
    """Something with an identifier: a peripheral or a central."""
    def __init__(self):
        self.uid = str(uuid.uuid4()).upper()

    def identifier(self): return self
    def UUIDString(self): return self.uid


class FarEnd:
    """The transport of the other device. Its radio has no limits."""
    def __init__(self, air): self.air = air
    async def start(self, host): self.host, self.link = host, None
    async def stop(self): ...
    def close(self, link): ...
    def identified(self, link, peer): ...

    def flush(self, link):
        while link == self.link and (f := self.host.next_frame(link)):
            self.air.to_mac(f)


class Peripheral(Thing):
    """Takes ROOM writes, sends them 10 ms later and says then that it is ready. If that call gets lost,
    it stands still until somebody writes again, as macOS 26 does."""
    ROOM = 8

    def __init__(self, t, far, swallow=()):
        super().__init__()
        self.t, self.far, self.swallow = t, far, set(swallow)
        self.room, self.readies, self.writes, self.dead, self.silent, self.connects = self.ROOM, 0, 0, False, False, 0

    def state(self): return 0
    def setDelegate_(self, d): ...
    def maximumWriteValueLengthForType_(self, t): return 244
    def canSendWriteWithoutResponse(self): return self.room > 0 and not self.dead and not self.silent
    def to_mac(self, f): self.t.loop.call_later(0.01, self.t.notified, self, f)

    def setNotifyValue_forCharacteristic_(self, on, c):
        self.t.delegate.post(self.up)

    def up(self):
        self.dead, self.room = False, self.ROOM
        self.far.link = self.far.host.link_up(initiator=False, mtu=244)
        self.t.outbound_ready(self, 244)

    def writeValue_forCharacteristic_type_(self, v, c, t):
        self.writes += 1
        self.silent = False
        if self.dead:
            return
        self.room = max(0, self.room - 1)
        data = bytes(v)
        self.t.loop.call_soon_threadsafe(self.t.loop.call_later, 0.01, self.arrive, data)

    def arrive(self, data):
        if self.far.link is None or self.dead:
            return
        self.far.host.received(self.far.link, data)
        if self.room < self.ROOM:
            full, self.room = self.room == 0, self.room + 1
            if full and not self.silent:
                self.readies += 1
                self.silent = self.readies in self.swallow
                if not self.silent:
                    dispatch_async(self.t.queue, lambda: self.t.delegate.peripheralIsReadyToSendWriteWithoutResponse_(self))


class Manager:
    """CBCentralManager and CBPeripheralManager."""
    def __init__(self, t): self.t, self.cancelled, self.full, self.sent, self.refused = t, 0, False, [], 0
    def connectPeripheral_options_(self, p, o):
        p.connects += 1
        self.t.delegate.post(self.t.discovered, p, "rx", "tx")

    def cancelPeripheralConnection_(self, p):
        self.cancelled += 1
        self.t.delegate.post(self.gone, p)

    def gone(self, p):
        link, p.far.link = p.far.link, None
        if link is not None:
            p.far.host.link_down(link)
        self.t.dropped(p, False)

    def updateValue_forCharacteristic_onSubscribedCentrals_(self, v, c, to):
        if self.full:
            self.refused += 1
            return False
        self.sent.append(bytes(v))
        return True

    def stopScan(self): ...
    def stopAdvertising(self): ...
    def removeAllServices(self): ...


class Transport(cb.CoreBluetoothTransport):
    async def start(self, host):
        self.host, self.loop = host, asyncio.get_running_loop()
        self.delegate = cb._Delegate.alloc().initWithTransport_(self)
        self.queue = dispatch_queue_create(b"test", DISPATCH_QUEUE_SERIAL)
        self.central = self.server = Manager(self)
        self.tasks = [self.loop.create_task(self._watchdog())]


def run(coro):
    return asyncio.run(asyncio.wait_for(coro, 40))


async def pair(tmp_path, **kw):
    t, far = Transport(), FarEnd(None)
    mac = Messenger("mac", identity=Identity.new(), transport=t, downloads=tmp_path)
    phone = Messenger("phone", identity=Identity.new(), transport=far, downloads=tmp_path)
    await mac.start(), await phone.start()
    far.air = p = Peripheral(t, far, **kw)
    t.consider(p, None)
    await mac.wait_for_peer("phone", 5)
    return t, p, mac, phone


def test_a_lost_ready_call_costs_about_a_second(tmp_path):
    async def go():
        times = []
        for swallow in ((), (20,), (10, 20)):
            t, p, mac, phone = await pair(tmp_path, swallow=swallow)
            start = time.monotonic()
            await mac.send(phone.id, os.urandom(100_000))
            times.append(time.monotonic() - start)
            assert p.readies > 25 and t.stalls == 0 and p.connects == 1
            assert t.pushes == len(swallow)
            await mac.stop(), await phone.stop()
        print(times)
        assert times[1] - times[0] < 2 and times[2] - times[0] < 4
    run(go())


def test_a_dead_link_is_started_again(tmp_path, monkeypatch):
    monkeypatch.setattr(cb, "STUCK", 3.0)

    async def go():
        t, p, mac, phone = await pair(tmp_path)
        sending = asyncio.create_task(mac.send(phone.id, os.urandom(200_000)))
        await asyncio.sleep(0.2)
        p.dead = True  # still "connected", takes nothing, and nothing written arrives
        while not t.stalls:
            await asyncio.sleep(0.1)
        assert t.pushes >= 2 and t.central.cancelled == 1
        await asyncio.sleep(1.2)
        t.consider(p, None)  # it advertises again
        await sending
        assert p.connects == 2
        await mac.stop(), await phone.stop()
    run(go())


def test_frames_stay_in_order(tmp_path):
    async def go():
        t, p, mac, phone = await pair(tmp_path)
        await mac.send(phone.id, os.urandom(50_000))
        assert phone._node.stats()["frames_lost"] == 0
        await mac.stop(), await phone.stop()
    run(go())


def test_searching(tmp_path, caplog):
    """All the time while nobody is there whom we can talk to, also if there is a link; then half of the time."""
    async def go():
        t = Transport()
        async with Messenger("mac", identity=Identity.new(), transport=t, downloads=tmp_path) as mac:
            t.central_on, scans = True, []
            t.scan = lambda: setattr(t, "scanning", True)

            def share():
                scans.clear()
                for _ in range(16):
                    t.traffic = 0
                    t.housekeep()
                    scans.append(t.scanning)
                return sum(scans) / 16
            assert share() == 1
            link = mac.link_up(initiator=False, mtu=244)  # says nothing, or speaks another version
            assert share() == 1
            mac.link_down(link)
            p = Peripheral(t, far := FarEnd(None))
            far.air = p
            phone = Messenger("phone", identity=Identity.new(), transport=far, downloads=tmp_path)
            await phone.start()
            t.consider(p, None)
            await mac.wait_for_peer("phone", 5)
            assert share() == 0.5
            await mac.send(phone.id, os.urandom(20_000))
            # A write increments the peripheral counter before the outbox updates its own.
            # Finish the queued writes and ready callbacks before comparing both counters.
            dispatch_sync(t.queue, lambda: None)
            line = next(x for x in mac.describe_links() if "phone" in x)
            assert f"{p.writes} writes" in line and f"{p.readies} ready calls" in line
            with caplog.at_level("INFO"):
                for _ in range(3):
                    t.delegate.peripheralManagerDidStartAdvertising_error_(None, None)
                await asyncio.sleep(0.1)
            assert [r.getMessage() for r in caplog.records if "advertising" in r.getMessage()] == ["advertising: started"]
            await phone.stop()
    run(go())


class Central(Thing):
    def maximumUpdateValueLength(self): return 244


class Characteristic:
    def __init__(self): self.subscribers = []
    def subscribedCentrals(self): return self.subscribers


def test_notifications_that_are_not_taken(tmp_path, monkeypatch):
    monkeypatch.setattr(cb, "STUCK", 2.0)

    async def go():
        t = Transport()
        async with Messenger("mac", identity=Identity.new(), transport=t, downloads=tmp_path) as mac:
            c, t.tx = Central(), Characteristic()
            t.tx.subscribers = [c]
            t.server.full = True
            t.delegate.peripheralManager_central_didSubscribeToCharacteristic_(None, c, t.tx)
            await asyncio.sleep(0.3)
            assert len(mac.links) == 1 and t.server.refused
            while not t.stalls:
                await asyncio.sleep(0.1)
            assert not mac.links  # we cannot close the connection, but nobody is routed through it any more
            t.server.full = False
            t.written(c, b"\x23" + bytes(8))
            await asyncio.sleep(0.2)
            assert not mac.links  # not at once
            await asyncio.sleep(2)
            t.written(c, b"\x23" + bytes(8))
            await asyncio.sleep(0.2)
            assert len(mac.links) == 1 and t.restored == 1 and t.server.sent
    run(go())


def test_old_connection_ends_after_the_new_one_began(tmp_path):
    async def go():
        t = Transport()
        async with Messenger("mac", identity=Identity.new(), transport=t, downloads=tmp_path) as mac:
            c, t.tx = Central(), Characteristic()
            t.tx.subscribers = [c]
            t.delegate.peripheralManager_central_didSubscribeToCharacteristic_(None, c, t.tx)
            t.delegate.peripheralManager_central_didUnsubscribeFromCharacteristic_(None, c, t.tx)
            await asyncio.sleep(0.2)
            assert len(mac.links) == 1 and t.restored == 1
            t.tx.subscribers = []
            t.delegate.peripheralManager_central_didUnsubscribeFromCharacteristic_(None, c, t.tx)
            await asyncio.sleep(0.2)
            t.written(c, b"\x23" + bytes(8))  # late, from somebody who is gone
            await asyncio.sleep(0.2)
            assert not mac.links
    run(go())
