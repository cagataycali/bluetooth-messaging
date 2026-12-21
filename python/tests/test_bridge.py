"""Tests for the optional server's mesh client. No SDK or radio needed."""
import asyncio
import json
import os
import subprocess
import sys

import pytest

from bluetooth_messaging import Identity, Kind, Message, Messenger, TransferFailed
from bluetooth_messaging.bridge import AGENT_MIME, HISTORY, MAX_BYTES, Session, _TextPeer, open_session
from bluetooth_messaging.loopback import LoopbackTransport


def test_local_commands_do_not_load_or_save_an_identity(tmp_path):
    def run(*args):
        return subprocess.run([sys.executable, "-m", "bluetooth_messaging", *args], cwd=tmp_path,
                              env={**os.environ, "HOME": str(tmp_path)}, capture_output=True, timeout=15, text=True)

    result = run("demo", "Hello 🏔", "--json")
    assert result.returncode == 0, result.stderr
    receipt = json.loads(result.stdout)
    assert receipt["route"] == ["Ada", "Relay", "Workshop"]
    assert receipt["echo"] == "Hello 🏔" and receipt["delivered"] is True
    info = json.loads(run("doctor", "--json").stdout)
    assert info["loopback"] == "passed" and info["radio"] == "untested"
    assert run("demo", "   ").returncode == 1
    for args in (["--allow", "a" * 32], ["--bluetooth", "--allow", "*"], ["--bluetooth", "--allow", "Ada"]):
        rejected = run("mcp", *args)
        assert rejected.returncode == 2 and not rejected.stdout
    assert not (tmp_path / ".config/bluetooth-messaging").exists()


def test_real_mode_with_injected_radio_enforces_policy_before_storage(tmp_path, monkeypatch):
    transport, far, unknown = LoopbackTransport(), LoopbackTransport(), LoopbackTransport()
    monkeypatch.setattr("bluetooth_messaging.messenger.default_transport", lambda: transport)
    monkeypatch.setattr(Messenger, "_new_file", lambda *args: pytest.fail("attempted to store a file"))
    key = Identity.new()
    identity = tmp_path / "mcp"
    options = dict(bluetooth=True, identity=identity, allowed=[key.id.upper()])

    async def run():
        async with open_session(**options) as s:
            local = s.mesh.id
            async with Messenger("Same name", identity=key, transport=far, downloads=tmp_path) as allowed, \
                    Messenger("Same name", identity=Identity.new(), transport=unknown, downloads=tmp_path) as other:
                LoopbackTransport.connect(transport, far)
                LoopbackTransport.connect(transport, unknown)
                await s.mesh.wait_for_peer(other.id, 3)
                await s.mesh.wait_for_peer(allowed.id, 3)
                with pytest.raises(ValueError, match="not approved"):
                    await s.send(other.id, "no", 2)
                with pytest.raises(ValueError, match="No agent"):
                    await s.send(allowed.id, "no", 2, action="ask")
                with pytest.raises(TransferFailed):
                    await other.send(local, "not approved", timeout=2)
                for data in (b"x", b"x" * 8192):
                    with pytest.raises(TransferFailed):
                        await allowed.send(local, data, kind=Kind.FILE, timeout=2)
                with pytest.raises(TransferFailed):
                    await allowed.send(local, "x" * (MAX_BYTES + 1), timeout=2)
                assert not s.mesh._incoming and not s.messages
                await allowed.send(local, "private chat", timeout=2)
                assert (await s.inbox(0, 1, 1))["messages"][0]["text"] == "private chat"
                assert (await s.send(allowed.id, "acknowledged", 2))["delivered"]
        async with open_session(**options) as restarted:
            assert restarted.mesh.id == local and not restarted.messages

    asyncio.run(asyncio.wait_for(run(), 12))


def test_inbox_reports_evictions_and_replays_without_consuming(tmp_path):
    sender = Identity.new().id
    mesh = _TextPeer("Assistant", identity=Identity.new(), allowed=[sender],
                     downloads=tmp_path, transport=LoopbackTransport())
    s = Session(mesh, "demo")
    for n in range(HISTORY + 3):
        s._receive(Message(sender, n, Kind.TEXT, "text/plain", "", 1, b"x", None))
    first = asyncio.run(s.inbox(0, 2, 0))
    assert first["missed"] == 3 and first["next_cursor"] == 5
    assert first == asyncio.run(s.inbox(0, 2, 0))
    assert asyncio.run(s.inbox(5, 1, 0))["messages"][0]["cursor"] == 6
    with pytest.raises(ValueError, match="Cursor"):
        asyncio.run(s.inbox(999, 1, 0))
    after = s.cursor
    for n in range(2):
        s._receive(Message(sender, n, Kind.TEXT, "text/plain", "", MAX_BYTES, b"x" * MAX_BYTES, None))
    page = asyncio.run(s.inbox(after, 20, 0))
    assert page["next_cursor"] == after + 1 and len(page["messages"]) == 1


def test_agent_replies_require_the_expected_sender_id_and_active_request():
    async def run():
        async with open_session() as s:
            workshop, = s.agents
            other = next(i for i in s.mesh.peers if i != workshop)
            future = asyncio.get_running_loop().create_future()
            request = "0123456789abcdef"
            s.pending[request] = (workshop, future)

            def reply(sender, key, path):
                data = json.dumps({"v": 1, "type": "answer", "id": key, "text": "result", "path": path}).encode()
                s._receive(Message(sender, 1, Kind.DATA, AGENT_MIME, "", len(data), data, None))

            reply(other, request, [other])
            reply(workshop, "ffffffffffffffff", [workshop])
            reply(workshop, request, [other])
            assert not future.done()
            reply(workshop, request, [workshop])
            assert future.result() == ("answer", "result")
            s.pending.clear()
            reply(workshop, request, [workshop])
            assert not s.messages
            with pytest.raises(ValueError, match="16 KiB"):
                await s.send(workshop, "é" * 8192, 2, action="ask")
            with pytest.raises(ValueError, match="16 KiB"):
                await s.send(workshop, "é" * 8193, 2)
            assert not s.pending
    asyncio.run(run())


def test_timed_out_or_cancelled_questions_are_forgotten(tmp_path, monkeypatch):
    local, remote = LoopbackTransport(), LoopbackTransport()
    monkeypatch.setattr("bluetooth_messaging.messenger.default_transport", lambda: local)
    peer = Messenger("Silent agent", identity=Identity.new(), transport=remote, downloads=tmp_path)

    async def run():
        async with open_session(bluetooth=True, identity=tmp_path / "key", allowed=[peer.id]) as s, peer:
            LoopbackTransport.connect(local, remote)
            await s.mesh.wait_for_peer(peer.id, 3)
            peer.publish(f"agents/{peer.id}", '{"v":1,"does":"Waits"}')
            await asyncio.wait_for(s.announced.wait(), 3)
            with pytest.raises(ValueError, match="Delivered, but no answer"):
                await s.send(peer.id, "First", 1, action="ask")
            assert not s.pending
            task = asyncio.create_task(s.send(peer.id, "Second", 30, action="ask"))
            await asyncio.sleep(0)
            assert s.pending
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            assert not s.pending and not s.mesh._waiters
    asyncio.run(asyncio.wait_for(run(), 8))
