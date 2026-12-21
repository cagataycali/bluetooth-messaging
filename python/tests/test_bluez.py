"""The Linux transport with an imitation of BlueZ: no D-Bus, no radio."""
import asyncio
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
            setattr(m, x, type(x, (), {"__init__": lambda self, *a, **k: None, "READ": 0}))
    sys.modules["dbus_fast.service"].dbus_property = _decorator
    sys.modules["dbus_fast.service"].method = lambda *a, **k: lambda f: f

from bluetooth_messaging import Identity, Messenger
from bluetooth_messaging import bluez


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
