"""The Linux transport with an imitation of BlueZ: no D-Bus, no radio."""
import asyncio
import socket
import sys
import types

import pytest

try:
    import dbus_fast  # noqa: F401
except ImportError:  # the transport does not need a bus for what is tested here
    class _Any:
        def __init__(self, *a, **k): ...
        def __getattr__(self, name): return _Any()

    def _decorator(*a, **k):
        return a[0] if a and callable(a[0]) else lambda f: f
    for name, members in {"dbus_fast": ("BusType", "Message", "MessageType", "PropertyAccess", "Variant"), "dbus_fast.aio": ("MessageBus",),
                          "dbus_fast.service": ("ServiceInterface",)}.items():
        m = sys.modules[name] = types.ModuleType(name)
        for x in members:
            setattr(m, x, type(x, (), {"__init__": lambda self, *a, **k: None, "READ": 0, "SIGNAL": 4}))
    sys.modules["dbus_fast.service"].dbus_property = _decorator
    sys.modules["dbus_fast.service"].method = lambda *a, **k: lambda f: f

from bluetooth_messaging import Identity, Messenger
from bluetooth_messaging import bluez
from bluetooth_messaging.node import RX_UUID, SERVICE_UUID, TX_UUID


class Transport(bluez.BlueZTransport):
    """Every call to BlueZ is written down and succeeds."""
    async def start(self, host):
        self.host, self.loop, self.calls = host, asyncio.get_running_loop(), []
        self.tx = types.SimpleNamespace(sent=[], notify=lambda f: self.tx.sent.append(f))

    async def _call(self, path, interface, member, *a, **k):
        self.calls.append((path, member))

    async def stop(self): ...


def run(coro):
    return asyncio.run(asyncio.wait_for(coro, 20))


def test_old_connection_ends_after_the_new_one_began(tmp_path):
    async def go():
        t = Transport()
        async with Messenger("pi", identity=Identity.new(), transport=t, downloads=tmp_path) as pi:
            t.subscribed()
            t.written("/dev/1", b"\x23" + bytes(8))
            assert len(pi.links) == 1 and t.in_device == "/dev/1"
            t.unsubscribed()  # Connected = False of the old connection; BlueZ does not call StopNotify
            assert not pi.links
            t.written("/dev/1", b"\x23" + bytes(8))
            assert len(pi.links) == 1 and t.restored == 1 and t.in_device == "/dev/1"
            t.notifying = False  # StopNotify
            t.unsubscribed()
            t.written("/dev/1", b"\x23" + bytes(8))
            assert not pi.links
    run(go())


def test_core_gives_up_an_incoming_link(tmp_path):
    async def go():
        t = Transport()
        async with Messenger("pi", identity=Identity.new(), transport=t, downloads=tmp_path) as pi:
            t.subscribed()
            t.written("/dev/1", b"\x23" + bytes(8))
            t.close(t.in_link)
            assert not pi.links
            t.written("/dev/1", b"\x23" + bytes(8))
            assert not pi.links  # not at once
            await asyncio.sleep(0)
            assert ("/dev/1", "Disconnect") in t.calls
    run(go())


HELLO = b"\x23" + bytes(8)
VALUE = types.SimpleNamespace


class Peer(Transport):
    """One device that offers the messaging service. `during` runs inside a call, before BlueZ answers it."""
    path, rx, tx_path = "/dev/1", "/dev/1/service1/char1", "/dev/1/service1/char2"

    def __init__(self, during=lambda t, member: None):
        super().__init__()
        self.during, self.sockets, self.got = during, [], []

    async def _call(self, path, interface, member, *a, **k):
        self.calls.append((path, member))
        self.during(self, member)
        if member == "Get":
            return VALUE(body=[VALUE(value=True)])
        if member == "GetManagedObjects":
            return VALUE(body=[{self.rx: {bluez.CHAR: {"UUID": VALUE(value=RX_UUID)}}, self.tx_path: {bluez.CHAR: {"UUID": VALUE(value=TX_UUID)}}}])
        if member == "AcquireWrite":
            ours, theirs = socket.socketpair()
            self.sockets.append(theirs)
            return VALUE(body=[0, 247], unix_fds=[ours.detach()])

    def says(self, interface, **changed):
        """BlueZ reports a change of the device or of its characteristic."""
        self._signal(VALUE(message_type=bluez.MessageType.SIGNAL, member="PropertiesChanged",
                           path=self.path if interface == bluez.DEVICE else self.tx_path,
                           body=[interface, {k: VALUE(value=v) for k, v in changed.items()}]))

    async def connect(self):
        received = self.host.received
        self.host.received = lambda link, data: (self.got.append((link, data)), received(link, data))
        self.says(bluez.DEVICE, UUIDs=[SERVICE_UUID], RSSI=-50)
        while self.tasks:
            await asyncio.sleep(0)

    def members(self):
        return [m for _, m in self.calls]


def test_notifications_of_a_peer(tmp_path):
    async def go():
        # The first one arrives together with the answer to StartNotify, before the link is up.
        t = Peer(lambda t, member: member == "StartNotify" and t.says(bluez.CHAR, Value=HELLO))
        async with Messenger("pi", identity=Identity.new(), transport=t, downloads=tmp_path) as pi:
            await t.connect()
            assert len(pi.links) == 1
            link = t.outbound[t.path].link
            t.says(bluez.CHAR, Value=HELLO + b"2")
            assert t.got == [(link, HELLO), (link, HELLO + b"2")]
            # AcquireNotify makes bluetoothd before 5.84 crash when the peer refuses or leaves.
            assert "StartNotify" in t.members() and "AcquireNotify" not in t.members()
            t.close(link)
            await asyncio.sleep(0)
            assert (t.tx_path, "StopNotify") in t.calls and not pi.links
            t.says(bluez.CHAR, Value=HELLO)
            assert len(t.got) == 2
    run(go())


@pytest.mark.parametrize("refuses", [True, False])
def test_peer_refuses_the_subscription_or_leaves_before_it_is_confirmed(tmp_path, refuses):
    def during(t, member):
        if member == "StartNotify":
            if refuses:
                raise bluez.BlueZError("StartNotify: org.bluez.Error.NotPermitted")
            t.says(bluez.DEVICE, Connected=False)

    async def go():
        t = Peer(during)
        async with Messenger("pi", identity=Identity.new(), transport=t, downloads=tmp_path) as pi:
            await t.connect()
            assert not pi.links and not t.outbound and t.failures[t.path] == 1
            assert (t.path, "Disconnect") in t.calls
    run(go())
