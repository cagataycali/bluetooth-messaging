"""macOS transport: scans, advertises, connects and accepts connections at the same time.

CoreBluetooth works on a dispatch queue of its own, and its objects must only be used there. Used from
the event loop as well, they lose the call that says "I can take more", and the link stands still for
ever. So everything that touches them goes through _do(), and everything that changes our own state
goes through _Delegate.post(), back to the event loop.
"""
from __future__ import annotations

import asyncio
import logging
import time
from functools import partial

import objc
from CoreBluetooth import (CBUUID, CBCentralManager, CBMutableCharacteristic, CBMutableService, CBPeripheralManager)
from Foundation import NSData, NSObject
from libdispatch import DISPATCH_QUEUE_SERIAL, dispatch_async, dispatch_queue_create

from .node import RX_UUID, SERVICE_UUID, TX_UUID
from .outbox import Outbox

log = logging.getLogger(__name__)

SERVICE, RX, TX = (CBUUID.UUIDWithString_(u) for u in (SERVICE_UUID, RX_UUID, TX_UUID))
POWERED_ON, CONNECTED = 5, 2
STATES = {0: "starting", 1: "starting", 2: "unsupported", 3: "unauthorized", 4: "off", 5: "on"}
WITHOUT_RESPONSE = 1
PROP_WRITE_NR, PROP_WRITE, PROP_NOTIFY = 0x04, 0x08, 0x10
PERM_READ, PERM_WRITE = 0x01, 0x02
STUCK = 10.0  # seconds without taking a frame, then the link is started again


class Outbound:
    def __init__(self, peripheral):
        self.peripheral, self.rx, self.link, self.started, self.redundant = peripheral, None, None, time.monotonic(), False
        self.box: Outbox | None = None


class Inbound:
    def __init__(self, central, link, box):
        self.central, self.link, self.box = central, link, box


class _Delegate(NSObject, protocols=[objc.protocolNamed(p) for p in (
        "CBCentralManagerDelegate", "CBPeripheralDelegate", "CBPeripheralManagerDelegate")]):
    """Forwards callbacks from the dispatch queue to the event loop."""

    def initWithTransport_(self, t):
        self = objc.super(_Delegate, self).init()
        self.t = t
        return self

    @objc.python_method
    def post(self, f, *a):
        loop = self.t.loop
        if loop and not loop.is_closed():
            loop.call_soon_threadsafe(f, *a)

    def centralManagerDidUpdateState_(self, c):
        self.post(self.t.central_state, c.state())

    def centralManager_didDiscoverPeripheral_advertisementData_RSSI_(self, c, p, ad, rssi):
        name = ad.get("kCBAdvDataLocalName")
        self.post(self.t.consider, p, str(name) if name else None)

    def centralManager_didConnectPeripheral_(self, c, p):
        p.discoverServices_([SERVICE])

    def centralManager_didFailToConnectPeripheral_error_(self, c, p, e):
        self.post(self.t.dropped, p, True)

    def centralManager_didDisconnectPeripheral_error_(self, c, p, e):
        self.post(self.t.dropped, p, False)

    def peripheral_didDiscoverServices_(self, p, e):
        s = next((s for s in p.services() or [] if s.UUID() == SERVICE), None)
        p.discoverCharacteristics_forService_([RX, TX], s) if s else self.post(self.t.give_up, p)

    def peripheral_didDiscoverCharacteristicsForService_error_(self, p, s, e):
        ch = {c.UUID().UUIDString(): c for c in s.characteristics() or []}
        rx, tx = ch.get(RX.UUIDString()), ch.get(TX.UUIDString())
        self.post(self.t.discovered, p, rx, tx) if rx and tx else self.post(self.t.give_up, p)

    def peripheral_didUpdateNotificationStateForCharacteristic_error_(self, p, c, e):
        if c.isNotifying():
            self.post(self.t.outbound_ready, p, p.maximumWriteValueLengthForType_(WITHOUT_RESPONSE))

    def peripheral_didUpdateValueForCharacteristic_error_(self, p, c, e):
        v = c.value()
        if v is not None:
            self.post(self.t.notified, p, bytes(v))

    def peripheralIsReadyToSendWriteWithoutResponse_(self, p):
        if (o := self.t.outbound.get(_uid(p))) and o.box:
            self.t.pump(o.link, o.box, o.box.ready)

    def peripheral_didModifyServices_(self, p, services):
        if any(s.UUID() == SERVICE for s in services):
            self.post(self.t.give_up, p)

    def peripheralManagerDidUpdateState_(self, s):
        self.post(self.t.server_state, s.state())

    def peripheralManager_didAddService_error_(self, s, svc, e):
        self.post(self.t.advertise)

    def peripheralManagerDidStartAdvertising_error_(self, s, e):
        self.post(self.t.advertised, str(e.localizedDescription()) if e else None)

    def peripheralManager_central_didSubscribeToCharacteristic_(self, s, c, ch):
        self.post(self.t.subscribed, c, c.maximumUpdateValueLength())

    def peripheralManager_central_didUnsubscribeFromCharacteristic_(self, s, c, ch):
        # The end of an old connection can be reported after the beginning of the new one.
        self.post(self.t.unsubscribed, c, c.maximumUpdateValueLength() if self.t.is_subscribed(c) else None)

    def peripheralManager_didReceiveWriteRequests_(self, s, requests):
        for r in requests:
            if r.value() is not None:
                self.post(self.t.written, r.central(), bytes(r.value()))
        s.respondToRequest_withResult_(requests[0], 0)

    def peripheralManagerIsReadyToUpdateSubscribers_(self, s):
        for i in list(self.t.inbound.values()):
            self.t.pump(i.link, i.box, i.box.ready)


def _uid(p) -> str:
    return str(p.identifier().UUIDString())


class CoreBluetoothTransport:
    def __init__(self, *, central: bool = True, peripheral: bool = True):
        self.is_central, self.is_peripheral = central, peripheral
        self.loop = self.host = self.central = self.server = self.tx = None
        self.tasks: list[asyncio.Task] = []
        self.outbound: dict[str, Outbound] = {}
        self.inbound: dict[str, Inbound] = {}
        self.peer_of: dict[str, str] = {}
        self.retry_after: dict[str, float] = {}
        self.failures: dict[str, int] = {}
        self.rest: dict[str, float] = {}  # centrals whose link we gave up, and until when
        self.traffic, self.phase, self.scanning = 0, 0, False
        self.central_on = self.server_on = False
        self.advertising: str | None = "not yet"  # what was logged last; None: started
        self.pushes = self.stalls = self.restored = 0  # frames written anyway, links started again, links only the other side knew

    def _do(self, f, *a):
        """Run f on the queue of CoreBluetooth, in the order of the calls."""
        def call():  # libdispatch accepts a plain function only
            self._run(f, a)
        dispatch_async(self.queue, call)

    @staticmethod
    def _run(f, a):
        try:
            f(*a)
        except Exception:
            log.exception("bluetooth")

    async def start(self, host):
        self.host, self.loop = host, asyncio.get_running_loop()
        self.delegate = _Delegate.alloc().initWithTransport_(self)
        self.queue = dispatch_queue_create(b"bluetooth-messaging", DISPATCH_QUEUE_SERIAL)
        self.central = CBCentralManager.alloc().initWithDelegate_queue_(self.delegate, self.queue)
        self.server = CBPeripheralManager.alloc().initWithDelegate_queue_(self.delegate, self.queue)
        self.tasks = [self.loop.create_task(self._housekeeping()), self.loop.create_task(self._watchdog())]

    async def stop(self):
        for t in self.tasks:
            t.cancel()
        if self.central:
            self._do(self.central.stopScan)
            for o in self.outbound.values():
                self._do(self.central.cancelPeripheralConnection_, o.peripheral)
            self._do(self.server.stopAdvertising)
            self._do(self.server.removeAllServices)
            await asyncio.sleep(0.1)  # let the disconnects go out
        self.loop = None
        self.outbound.clear()
        self.inbound.clear()

    async def _housekeeping(self):
        while True:
            await asyncio.sleep(2)
            self.housekeep()

    def housekeep(self):
        # Scanning shares the radio with our connections: stop during transfers, and scan half of the time once
        # we are connected to somebody we can talk to. Not less, because a Mac cannot rely on being found.
        busy, linked = self.traffic > 20, self.host.is_linked()
        self.traffic, self.phase = 0, (self.phase + 1) % 8
        if busy or (linked and self.phase >= 4):
            if self.scanning:
                self._do(self.central.stopScan)
                self.scanning = False
        elif not self.scanning or self.phase % 3 == 0:
            self.scan()
        self.advertise()

    async def _watchdog(self):
        while True:
            await asyncio.sleep(0.5)
            self.watch()

    def watch(self):
        """Get links moving again that stand still, whatever the reason is."""
        for uid, o in list(self.outbound.items()):
            if o.link is None and time.monotonic() - o.started > 20:
                self.give_up(o.peripheral)
                self._drop(uid, True)
            elif o.box and self._is_stuck(o.link, o.box):
                self.give_up(o.peripheral)
                self._drop(uid, False)
        for i in list(self.inbound.values()):
            if self._is_stuck(i.link, i.box):
                self._forget(i.central)

    def _is_stuck(self, link, box):
        if box.stuck() >= STUCK:
            self.stalls += 1
            log.info("link %d: Bluetooth has taken nothing for %.0f s, starting it again (%d so far)", link, box.stuck(), self.stalls)
            return True
        if box.wants_push():
            self.pushes += 1
            log.info("link %d: no sign from Bluetooth for %.1f s, writing one frame anyway (%d so far)", link, box.stuck(), self.pushes)
            self._do(self.pump, link, box, box.push)
        return False

    # ---- Central role ----

    def central_state(self, state):
        self.central_on = state == POWERED_ON
        self.host.bluetooth(STATES.get(state, "starting"))
        if state == POWERED_ON:
            self.scan()
        else:
            self.scanning = False
            for uid in list(self.outbound):
                self._drop(uid, False)

    def scan(self):
        if not self.is_central or not self.central_on:
            return
        self._do(self._scan, self.scanning)
        self.scanning = True

    def _scan(self, again):
        if again:
            self.central.stopScan()  # restarting makes it report devices again
        self.central.scanForPeripheralsWithServices_options_([SERVICE], None)
        for p in self.central.retrieveConnectedPeripheralsWithServices_([SERVICE]) or []:
            self.delegate.post(self.consider, p, None)

    def consider(self, p, name):
        uid = _uid(p)
        if uid in self.outbound or len(self.outbound) >= 6 or self.retry_after.get(uid, 0) > time.monotonic():
            return
        if uid in self.peer_of and self.host.is_linked(self.peer_of[uid]):
            return
        if name and len(name) == 8 and (self.host.id.startswith(name) or self.host.is_linked(name)):
            return  # the advertised name is the start of the peer ID: we already have this one
        self.outbound[uid] = Outbound(p)
        self._do(self._connect, p)

    def _connect(self, p):
        p.setDelegate_(self.delegate)
        if p.state() == CONNECTED:
            p.discoverServices_([SERVICE])
        else:
            self.central.connectPeripheral_options_(p, None)

    def give_up(self, p):
        self._do(self.central.cancelPeripheralConnection_, p)

    def discovered(self, p, rx, tx):
        if o := self.outbound.get(_uid(p)):
            o.rx = rx
            self._do(p.setNotifyValue_forCharacteristic_, True, tx)

    def outbound_ready(self, p, mtu):
        o = self.outbound.get(_uid(p))
        if o and o.link is None:
            o.box = Outbox(partial(self._write, p, o.rx))
            o.link = self.host.link_up(initiator=True, mtu=mtu)
            if o.link is None:
                self.give_up(p)

    @staticmethod
    def _write(p, rx, frame, force):
        if not force and not p.canSendWriteWithoutResponse():
            return False
        p.writeValue_forCharacteristic_type_(NSData.dataWithBytes_length_(frame, len(frame)), rx, WITHOUT_RESPONSE)
        return True

    def notified(self, p, data):
        self.traffic += 1
        o = self.outbound.get(_uid(p))
        if o and o.link is not None:
            self.host.received(o.link, data)

    def dropped(self, p, failed):
        o = self.outbound.get(_uid(p))
        self._drop(_uid(p), failed or (o is not None and o.link is None))

    def _drop(self, uid, failed):
        o = self.outbound.pop(uid, None)
        if not o:
            return
        n = self.failures[uid] = self.failures.get(uid, 0) + 1 if failed else 0
        self.retry_after[uid] = time.monotonic() + (min(60, 2 ** n) if failed else 30 if o.redundant else 1)
        if o.link is not None:
            self.host.link_down(o.link)

    # ---- Peripheral role ----

    def server_state(self, state):
        self.server_on = state == POWERED_ON
        if not self.server_on:
            for i in self.inbound.values():
                self.host.link_down(i.link)
            self.inbound.clear()
            self.tx = None
            return
        make = CBMutableCharacteristic.alloc().initWithType_properties_value_permissions_
        rx = make(RX, PROP_WRITE | PROP_WRITE_NR, None, PERM_WRITE)
        self.tx = make(TX, PROP_NOTIFY, None, PERM_READ)
        svc = CBMutableService.alloc().initWithType_primary_(SERVICE, True)
        svc.setCharacteristics_([rx, self.tx])
        self._do(self.server.addService_, svc)

    def advertise(self):
        if self.is_peripheral and self.tx is not None and self.server_on:
            self._do(self._advertise)

    def _advertise(self):
        if not self.server.isAdvertising():
            self.server.startAdvertising_({"kCBAdvDataServiceUUIDs": [SERVICE], "kCBAdvDataLocalName": self.host.id[:8]})

    def advertised(self, error):
        """Says only that macOS has accepted it. Phones were seen not to find a Mac although it had."""
        if error != self.advertising:
            self.advertising = error
            log.log(logging.WARNING if error else logging.INFO, "advertising: %s", error or "started")

    def is_subscribed(self, c):
        """On the queue: does CoreBluetooth know this central as a subscriber?"""
        return self.tx is not None and any(_uid(x) == _uid(c) for x in self.tx.subscribedCentrals() or [])

    def subscribed(self, c, mtu):
        self.unsubscribed(c)
        link = self.host.link_up(initiator=False, mtu=mtu)
        if link is not None:
            self.inbound[_uid(c)] = Inbound(c, link, Outbox(partial(self._update, c)))

    def unsubscribed(self, c, still=None):
        if i := self.inbound.pop(_uid(c), None):
            self.host.link_down(i.link)
        if still is not None:
            self.restore(c, still)

    def _forget(self, c):
        """We cannot close a connection that the other side has opened."""
        self.rest[_uid(c)] = time.monotonic() + STUCK
        self.unsubscribed(c)

    def restore(self, c, mtu):
        """The central believes that the link is up, so it has to be up here too."""
        if _uid(c) not in self.inbound and self.rest.get(_uid(c), 0) < time.monotonic():
            self.restored += 1
            log.info("a link that only the other side knew is up again (%d so far)", self.restored)
            self.subscribed(c, mtu)

    def written(self, c, data):
        self.traffic += 1
        if i := self.inbound.get(_uid(c)):
            self.host.received(i.link, data)
        elif self.rest.get(_uid(c), 0) < time.monotonic():
            self._do(self._look, c)

    def _look(self, c):
        if self.is_subscribed(c):
            self.delegate.post(self.restore, c, c.maximumUpdateValueLength())

    def _update(self, c, frame, force):  # a full queue refuses in any case
        return self.server.updateValue_forCharacteristic_onSubscribedCentrals_(NSData.dataWithBytes_length_(frame, len(frame)), self.tx, [c])

    # ---- Transport interface ----

    def _box(self, link):
        return next((x.box for x in (*self.outbound.values(), *self.inbound.values()) if x.link == link), None)

    def flush(self, link):
        box = self._box(link)
        if box and box.fill(partial(self.host.next_frame, link)):
            self._do(self.pump, link, box)

    def pump(self, link, box, how=None):
        """On the queue: hand over what waits, and ask the event loop for more if there is room."""
        if (how or box.pump)():
            self.delegate.post(self._more, link, box)

    def _more(self, link, box):
        self.traffic += box.sent - box.counted
        box.counted = box.sent
        if self._box(link) is box:
            self.flush(link)

    def close(self, link):
        for o in list(self.outbound.values()):
            if o.link == link:
                o.redundant = True
                self.give_up(o.peripheral)
        for i in list(self.inbound.values()):
            if i.link == link:
                self._forget(i.central)

    def describe(self, link):
        box = self._box(link)
        return (f"{box.sent} writes, {box.readies} ready calls, {box.forced} pushed, "
                f"{len(box.waiting)} frames at Bluetooth for {box.stuck():.0f} s") if box else ""

    def identified(self, link, peer_id):
        for uid, o in self.outbound.items():
            if o.link == link:
                self.peer_of[uid] = peer_id
                self.failures[uid] = 0
