"""Linux transport: talks to BlueZ over D-Bus as central and peripheral at the same time.

BlueZ cannot address a notification to one of several subscribed centrals, so this end accepts
one incoming connection at a time. It announces that it "dials": when a peer connects to us and
we can also connect to it, our own connection is kept and the incoming slot becomes free again.

Notifications of a peer come through StartNotify, never AcquireNotify: if the peer refuses the
subscription, or leaves before it is confirmed, AcquireNotify makes bluetoothd before 5.84 use
freed memory and crash about 30 seconds later.
"""
from __future__ import annotations

import asyncio
import logging
import os
import socket
import time

from dbus_fast import BusType, Message, MessageType, PropertyAccess, Variant
from dbus_fast.aio import MessageBus
from dbus_fast.service import ServiceInterface, dbus_property, method

from .node import RX_UUID, SERVICE_UUID, TX_UUID

log = logging.getLogger(__name__)
BLUEZ = "org.bluez"
ADAPTER, DEVICE, CHAR = "org.bluez.Adapter1", "org.bluez.Device1", "org.bluez.GattCharacteristic1"
PROPS, OBJECTS = "org.freedesktop.DBus.Properties", "org.freedesktop.DBus.ObjectManager"
APP = "/io/bluetooth_messaging"
STUCK = 10.0  # seconds without taking a frame, then the link is started again
FRAMES_PER_SLOT, SLOT = 4, 0.012  # pace for notifications: D-Bus signals give no back-pressure


class BlueZError(Exception):
    pass


class _Service(ServiceInterface):
    def __init__(self):
        super().__init__("org.bluez.GattService1")

    @dbus_property(access=PropertyAccess.READ)
    def UUID(self) -> "s":  # noqa: F821
        return SERVICE_UUID

    @dbus_property(access=PropertyAccess.READ)
    def Primary(self) -> "b":  # noqa: F821
        return True


class _Characteristic(ServiceInterface):
    def __init__(self, uuid, flags, transport):
        super().__init__(CHAR)
        self.uuid, self.flags, self.t, self.value = uuid, flags, transport, b""

    @dbus_property(access=PropertyAccess.READ)
    def UUID(self) -> "s":  # noqa: F821
        return self.uuid

    @dbus_property(access=PropertyAccess.READ)
    def Service(self) -> "o":  # noqa: F821
        return f"{APP}/service0"

    @dbus_property(access=PropertyAccess.READ)
    def Flags(self) -> "as":  # noqa: F821, F722
        return self.flags

    @dbus_property(access=PropertyAccess.READ)
    def Value(self) -> "ay":  # noqa: F821
        return self.value

    @method()
    def WriteValue(self, value: "ay", options: "a{sv}"):  # noqa: F821, F722
        device = options.get("device")
        self.t.written(device.value if device else None, bytes(value))

    @method()
    def StartNotify(self):
        self.t.subscribed()

    @method()
    def StopNotify(self):
        self.t.notifying = False
        self.t.unsubscribed()

    def notify(self, value: bytes):
        self.value = value
        self.emit_properties_changed({"Value": value})


class _Advertisement(ServiceInterface):
    def __init__(self, name):
        super().__init__("org.bluez.LEAdvertisement1")
        self.local_name = name  # not self.name: the base class keeps the interface name there

    @dbus_property(access=PropertyAccess.READ)
    def Type(self) -> "s":  # noqa: F821
        return "peripheral"

    @dbus_property(access=PropertyAccess.READ)
    def ServiceUUIDs(self) -> "as":  # noqa: F821, F722
        return [SERVICE_UUID]

    @dbus_property(access=PropertyAccess.READ)
    def LocalName(self) -> "s":  # noqa: F821
        return self.local_name

    @method()
    def Release(self):
        pass


class Outbound:
    def __init__(self, path):
        self.path, self.link, self.wfd, self.waiting, self.since = path, None, None, False, 0.0
        self.tx = None  # the peer's characteristic that notifies us, once we asked for it
        self.early: list[bytes] = []  # what it sent before its link was up
        self.ended = False  # it disconnected before its link was up


class BlueZTransport:
    dials = True

    def __init__(self, adapter: str | None = None, *, central: bool = True, peripheral: bool = True):
        self.wanted, self.is_central, self.is_peripheral = adapter, central, peripheral
        self.host = self.bus = self.adapter = self.loop = None
        self.outbound: dict[str, Outbound] = {}
        self.devices: dict[str, dict] = {}
        self.peer_of: dict[str, str] = {}
        self.retry_after: dict[str, float] = {}
        self.failures: dict[str, int] = {}
        self.in_link = self.in_device = None
        self.notifying = False  # BlueZ has a subscriber, whatever we think about its link
        self.stalls = self.restored = 0
        self.rest = 0.0  # do not restore the incoming link before this time
        self.advertising = self.pacing = self.discovering = False
        self.traffic = self.phase = 0
        self.connecting = asyncio.Lock()
        self.tasks: set[asyncio.Task] = set()

    # ---- D-Bus helpers ----

    async def _call(self, path, interface, member, signature="", body=(), destination=BLUEZ, timeout=25):
        m = Message(destination=destination, path=path, interface=interface, member=member, signature=signature, body=list(body))
        r = await asyncio.wait_for(self.bus.call(m), timeout)
        if r.message_type == MessageType.ERROR:
            raise BlueZError(f"{member}: {r.error_name}: {r.body[0] if r.body else ''}")
        return r

    def _spawn(self, coro):
        t = self.loop.create_task(coro)
        self.tasks.add(t)
        t.add_done_callback(self._done)

    def _done(self, t):
        self.tasks.discard(t)
        if not t.cancelled() and t.exception():
            log.warning("bluetooth: %s", t.exception())

    async def _objects(self):
        return (await self._call("/", OBJECTS, "GetManagedObjects")).body[0]

    # ---- Life cycle ----

    async def start(self, host):
        self.host, self.loop = host, asyncio.get_running_loop()
        self.bus = await MessageBus(bus_type=BusType.SYSTEM, negotiate_unix_fd=True).connect()
        objects = await self._objects()
        adapters = [p for p, i in objects.items() if ADAPTER in i and (not self.wanted or p.endswith(self.wanted))]
        if not adapters:
            raise BlueZError("no Bluetooth adapter found")
        self.adapter = adapters[0]
        self.devices = {p: {k: v.value for k, v in i[DEVICE].items()} for p, i in objects.items() if DEVICE in i}
        await self._call(self.adapter, PROPS, "Set", "ssv", [ADAPTER, "Powered", Variant("b", True)])
        self.bus.add_message_handler(self._signal)
        for rule in (f"type='signal',sender='{BLUEZ}',interface='{OBJECTS}'",
                     f"type='signal',sender='{BLUEZ}',interface='{PROPS}',path_namespace='{self.adapter}'"):
            await self._call("/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", [rule], "org.freedesktop.DBus")
        if self.is_peripheral:
            await self._serve()
        if self.is_central:
            await self._discover(True)
        self.host.bluetooth("on")
        self._spawn(self._housekeeping())

    async def _serve(self):
        self.tx = _Characteristic(TX_UUID, ["notify"], self)
        self.bus.export(f"{APP}/service0", _Service())
        self.bus.export(f"{APP}/service0/char0", _Characteristic(RX_UUID, ["write", "write-without-response"], self))
        self.bus.export(f"{APP}/service0/char1", self.tx)
        self.bus.export(f"{APP}/ad", _Advertisement(self.host.id[:8]))
        await self._call(self.adapter, "org.bluez.GattManager1", "RegisterApplication", "oa{sv}", [APP, {}])
        await self._advertise(True)

    async def stop(self):
        for t in list(self.tasks):
            t.cancel()
        if not self.bus:
            return
        for o in list(self.outbound.values()):
            o.tx = None  # ends with the connection, below
            self._release(o)
            try:
                await self._call(o.path, DEVICE, "Disconnect", timeout=5)
            except (BlueZError, TimeoutError, asyncio.TimeoutError):
                pass
        self.outbound.clear()
        for iface, member, path in (("org.bluez.LEAdvertisingManager1", "UnregisterAdvertisement", f"{APP}/ad"),
                                    ("org.bluez.GattManager1", "UnregisterApplication", APP)):
            try:
                await self._call(self.adapter, iface, member, "o", [path], timeout=5)
            except (BlueZError, TimeoutError, asyncio.TimeoutError):
                pass
        self.bus.disconnect()
        self.bus = None

    async def _housekeeping(self):
        while True:
            await asyncio.sleep(2)
            busy, self.traffic, self.phase = self.traffic > 20, 0, (self.phase + 1) % 8
            self.watch()
            if self.is_peripheral:
                await self._advertise(self.in_link is None)
            if self.is_central and not self.connecting.locked():
                # Discovery shares the radio with our connections; see the macOS transport. While
                # the incoming slot is taken, keep looking so that we can free it.
                want = not busy and (not self.host.is_linked() or self.in_link is not None or self.phase < 2)
                if want != self.discovering or (want and self.phase % 4 == 0):
                    await self._discover(want)

    def watch(self):
        """A connection that has taken nothing for ten seconds is started again."""
        for o in list(self.outbound.values()):
            if o.waiting and time.monotonic() - o.since > STUCK:
                self.stalls += 1
                log.info("link %d: Bluetooth has taken nothing for %.0f s, starting it again (%d so far)", o.link, time.monotonic() - o.since, self.stalls)
                self.close(o.link)

    async def _discover(self, on):
        self.discovering = on
        try:
            if on:
                f = {"UUIDs": Variant("as", [SERVICE_UUID]), "Transport": Variant("s", "le")}
                await self._call(self.adapter, ADAPTER, "SetDiscoveryFilter", "a{sv}", [f])
            await self._call(self.adapter, ADAPTER, "StartDiscovery" if on else "StopDiscovery")
        except BlueZError as e:
            if "InProgress" not in str(e) and on:
                log.debug("discovery: %s", e)

    async def _advertise(self, on):
        if on == self.advertising:
            return
        self.advertising = on
        m = "RegisterAdvertisement" if on else "UnregisterAdvertisement"
        try:
            await self._call(self.adapter, "org.bluez.LEAdvertisingManager1", m, "oa{sv}" if on else "o", [f"{APP}/ad", {}] if on else [f"{APP}/ad"])
        except BlueZError as e:
            self.advertising = not on
            log.warning("bluetooth: %s", e)

    # ---- Signals from BlueZ ----

    def _signal(self, m: Message):
        if m.message_type != MessageType.SIGNAL:
            return
        if m.member == "InterfacesAdded" and DEVICE in m.body[1]:
            self._device(m.body[0], m.body[1][DEVICE])
        elif m.member == "InterfacesRemoved" and DEVICE in m.body[1]:
            self.devices.pop(m.body[0], None)
        elif m.member == "PropertiesChanged" and m.body[0] == DEVICE:
            self._device(m.path, m.body[1])
        elif m.member == "PropertiesChanged" and m.body[0] == CHAR and "Value" in m.body[1]:
            self._notified(m.path, bytes(m.body[1]["Value"].value))

    def _device(self, path, changed):
        d = self.devices.setdefault(path, {})
        d.update({k: v.value for k, v in changed.items()})
        if "Connected" in changed and not changed["Connected"].value:
            if path in self.outbound:
                if self.outbound[path].link is not None:
                    self._drop(path, False)
                else:
                    self.outbound[path].ended = True
            if path == self.in_device:
                self.unsubscribed()
        if "RSSI" in changed or "UUIDs" in changed:
            self._consider(path, d)

    # ---- Central role ----

    def _consider(self, path, d):
        if path in self.outbound or self.retry_after.get(path, 0) > time.monotonic() or self.connecting.locked():
            return
        # Other programs' scans make BlueZ report devices outside our filter too.
        if not self.is_central or SERVICE_UUID not in d.get("UUIDs", ()):
            return
        name = d.get("Name", "")
        peer = self.peer_of.get(path) or (name if len(name) == 8 else None)
        if peer and (self.host.id.startswith(peer) or self.host.is_linked(peer, ignore=self.in_link)):
            return
        self.outbound[path] = Outbound(path)
        self._spawn(self._connect(self.outbound[path]))

    async def _connect(self, o):
        async with self.connecting:
            try:
                await self._discover(False)  # many controllers cannot scan and connect at once
                await self._call(o.path, DEVICE, "Connect")
                o.ended = False
                for _ in range(100):
                    r = await self._call(o.path, PROPS, "Get", "ss", [DEVICE, "ServicesResolved"])
                    if r.body[0].value:
                        break
                    await asyncio.sleep(0.1)
                chars = {i[CHAR]["UUID"].value: p for p, i in (await self._objects()).items() if CHAR in i and p.startswith(o.path + "/")}
                if RX_UUID not in chars or TX_UUID not in chars:
                    raise BlueZError("the device does not offer the messaging service")
                w = await self._call(chars[RX_UUID], CHAR, "AcquireWrite", "a{sv}", [{}])
                o.wfd, mtu = w.unix_fds[w.body[0]], w.body[1]
                os.set_blocking(o.wfd, False)
                with socket.socket(fileno=os.dup(o.wfd)) as s:  # a short queue keeps latency low
                    s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 8192)
                o.tx = chars[TX_UUID]
                await self._call(o.tx, CHAR, "StartNotify")
                if o.ended:
                    raise BlueZError("the connection ended")
                o.link = self.host.link_up(initiator=True, mtu=min(mtu - 3, 512))
                if o.link is None:
                    raise BlueZError("too many links")
                self.failures[o.path] = 0
                for data in o.early:
                    self.host.received(o.link, data)
                o.early.clear()
            except (BlueZError, TimeoutError, asyncio.TimeoutError) as e:
                log.info("could not connect to %s: %s", o.path, e or "timeout")
                self._drop(o.path, True)
                if o.path != self.in_device:
                    try:
                        await self._call(o.path, DEVICE, "Disconnect")
                    except (BlueZError, TimeoutError, asyncio.TimeoutError):
                        pass
            finally:
                await self._discover(True)

    def _notified(self, path, data):
        o = next((o for o in self.outbound.values() if o.tx == path), None)
        if not o:
            return
        self.traffic += 1
        if o.link is None:
            o.early.append(data)
        else:
            self.host.received(o.link, data)

    def _release(self, o):
        if o.wfd is not None:
            self.loop.remove_writer(o.wfd)
            os.close(o.wfd)
        if o.tx:  # the connection may go on in the other direction
            self._spawn(self._unsubscribe(o.tx))
        o.wfd = o.tx = None

    async def _unsubscribe(self, tx):
        try:
            await self._call(tx, CHAR, "StopNotify", timeout=5)
        except (BlueZError, TimeoutError, asyncio.TimeoutError):
            pass  # it ended with the connection

    def _drop(self, path, failed):
        o = self.outbound.pop(path, None)
        if not o:
            return
        self._release(o)
        n = self.failures[path] = self.failures.get(path, 0) + 1 if failed else 0
        self.retry_after[path] = time.monotonic() + (min(60, 2 ** n) if failed else 1)
        if o.link is not None:
            self.host.link_down(o.link)

    def _writable(self, o):
        self.loop.remove_writer(o.wfd)
        o.waiting = False
        self.flush(o.link)

    # ---- Peripheral role ----

    def subscribed(self):
        self.notifying = True
        if self.in_link is None:
            self.in_link = self.host.link_up(initiator=False, mtu=0)  # unknown here: the core measures it
            self._spawn(self._advertise(False))

    def unsubscribed(self):
        link, self.in_link, self.in_device = self.in_link, None, None
        if link is not None:
            self.host.link_down(link)
            self._spawn(self._advertise(True))

    def written(self, device, value):
        if self.in_link is None:
            # The end of an old connection can be reported after the beginning of the new one. Then we have
            # dropped the link, while BlueZ does not call StartNotify again and the peer believes in it.
            if not self.notifying or self.rest > time.monotonic():
                return
            self.restored += 1
            log.info("a link that only the other side knew is up again (%d so far)", self.restored)
            self.subscribed()
        self.traffic += 1
        if self.in_device is None:
            self.in_device = device
        if device != self.in_device:
            self._spawn(self._call(device, DEVICE, "Disconnect"))
            return
        self.host.received(self.in_link, value)

    def _notify_slot(self):
        self.pacing = False
        if self.in_link is not None:
            self.flush(self.in_link)

    # ---- Transport interface ----

    def flush(self, link):
        if link == self.in_link:
            if self.pacing:
                return
            for _ in range(FRAMES_PER_SLOT):
                f = self.host.next_frame(link)
                if f is None:
                    return
                self.traffic += 1
                self.tx.notify(f)
            self.pacing = True
            self.loop.call_later(SLOT, self._notify_slot)
            return
        o = next((o for o in self.outbound.values() if o.link == link), None)
        if not o or o.wfd is None or o.waiting:
            return
        while True:
            # Ask before taking a frame: a frame that does not fit would be lost.
            if not _can_write(o.wfd):
                o.waiting, o.since = True, time.monotonic()
                self.loop.add_writer(o.wfd, self._writable, o)
                return
            f = self.host.next_frame(link)
            if f is None:
                return
            self.traffic += 1
            try:
                os.write(o.wfd, f)
            except BlockingIOError:
                pass  # lost; the transfer layer sends it again
            except OSError:
                self.loop.call_soon(self._drop, o.path, False)
                return

    def close(self, link):
        if link == self.in_link:  # nobody answers there
            device, self.rest = self.in_device, time.monotonic() + STUCK
            self.unsubscribed()
            if device and device not in self.outbound:
                self._spawn(self._call(device, DEVICE, "Disconnect"))
            return
        o = next((o for o in self.outbound.values() if o.link == link), None)
        if not o:
            return
        self._drop(o.path, False)
        if o.path != self.in_device:  # both directions share one radio connection: keep it then
            self._spawn(self._call(o.path, DEVICE, "Disconnect"))

    def identified(self, link, peer_id):
        if link == self.in_link and self.in_device:
            self.peer_of[self.in_device] = peer_id
        for o in self.outbound.values():
            if o.link == link:
                self.peer_of[o.path] = peer_id


def _can_write(fd: int) -> bool:
    import select
    p = select.poll()
    p.register(fd, select.POLLOUT)
    return any(ev & select.POLLOUT for _, ev in p.poll(0))
