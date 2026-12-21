"""A text-only mesh client shared by the local walkthrough and the MCP server."""
from __future__ import annotations

import asyncio
import json
import re
import secrets
import time
from collections import deque
from contextlib import AsyncExitStack, asynccontextmanager
from pathlib import Path
from tempfile import TemporaryDirectory

from . import (BluetoothState, CoreError, Identity, Kind, Message, Messenger, PeerDown, PeerUp,
               Published, TransferFailed, __version__)
from ._core import lib
from .loopback import LoopbackTransport

AGENT_MIME = "application/x-btm-agent+json"
MAX_BYTES = 16 * 1024
HISTORY = 64


def peer_id(value: str) -> str:
    if not re.fullmatch(r"[a-fA-F0-9]{32}", value):
        raise ValueError("Use the full 32-digit hexadecimal device ID from list_peers.")
    return value.lower()


def _decode(data: bytes) -> dict:
    try:
        obj = json.loads(data.decode())
    except (ValueError, RecursionError):
        return {}
    return obj if isinstance(obj, dict) and obj.get("v") == 1 else {}


def _packet(kind: str, request: str, sender: str, text: str) -> bytes:
    # The wire format used by the Strands adapters, see agents/PROTOCOL.md.
    item = {"v": 1, "type": kind, "id": request, "path": [sender], "text": text}
    data = json.dumps(item, ensure_ascii=False, separators=(",", ":")).encode()
    if len(data) > MAX_BYTES:
        raise ValueError("The agent request must fit in 16 KiB including the JSON envelope.")
    return data


class _TextPeer(Messenger):
    """Refuse other content before Messenger can create a file or acknowledge delivery."""

    def __init__(self, *args, allowed, **kwargs):
        self.allowed = frozenset(peer_id(i) for i in allowed)
        super().__init__(*args, relay=False, media=False, auto_accept=MAX_BYTES, **kwargs)

    def _store(self, event):
        if event["type"] in (lib.BTM_EV_MESSAGE, lib.BTM_EV_OFFER):
            agent = event["kind"] == Kind.DATA and event["mime"] == AGENT_MIME
            if (event["peer"] not in self.allowed or event["size"] > MAX_BYTES
                    or (event["kind"] != Kind.TEXT and not agent)):
                raise ValueError("This message is outside the bridge's receive policy.")
        super()._store(event)


class Session:
    def __init__(self, mesh: _TextPeer, mode: str):
        self.mesh = mesh
        self.mode = mode
        self.radio = "starting" if mode == "bluetooth" else "unused"
        self.agents: dict[str, str] = {}
        self.pending: dict[str, tuple[str, asyncio.Future]] = {}
        self.messages: deque[dict] = deque(maxlen=HISTORY)
        self.cursor = 0
        self.arrived = asyncio.Event()
        self.discovered = asyncio.Event()
        self.announced = asyncio.Event()

    def status(self):
        return {"version": __version__, "mode": self.mode, "radio": self.radio, "id": self.mesh.id, "name": self.mesh.name,
                "peers": len(self.mesh.peers), "allowed_ids": sorted(self.mesh.allowed),
                "latest_cursor": self.cursor, "retained": len(self.messages)}

    async def peers(self, wait_s: int = 0):
        if not self.mesh.peers and wait_s:
            self.discovered.clear()
            try:
                await asyncio.wait_for(self.discovered.wait(), wait_s)
            except asyncio.TimeoutError:
                pass
        return [{"id": p.id, "name": p.name, "relays": p.hops, "allowed": p.id in self.mesh.allowed,
                 "agent": p.id in self.agents, "description": self.agents.get(p.id, "")}
                for p in sorted(self.mesh.peers.values(), key=lambda p: (p.hops, p.id))]

    async def inbox(self, after: int, limit: int, wait_s: int):
        if after > self.cursor:
            raise ValueError("Cursor is ahead of this session. Start again with after=0.")
        if after == self.cursor and wait_s:
            self.arrived.clear()
            try:
                await asyncio.wait_for(self.arrived.wait(), wait_s)
            except asyncio.TimeoutError:
                pass
        # A long chat should not fill the model's context in a single read.
        items, remaining = [], MAX_BYTES
        for message in self.messages:
            if message["cursor"] <= after:
                continue
            remaining -= len(message["text"].encode())
            if items and remaining < 0:
                break
            items.append(message)
            if len(items) == limit:
                break
        return {"messages": items, "next_cursor": items[-1]["cursor"] if items else after,
                "missed": max(0, self.cursor - len(self.messages) - after)}

    async def listen(self):
        async for e in self.mesh.events():
            if isinstance(e, BluetoothState):
                self.radio = e.state
            elif isinstance(e, PeerUp):
                self.discovered.set()
            elif isinstance(e, PeerDown):
                self.agents.pop(e.peer_id, None)
            elif isinstance(e, Published) and e.topic == f"agents/{e.sender}" and e.sender in self.mesh.peers:
                about = _decode(e.data)
                if isinstance(about.get("does"), str):
                    self.agents[e.sender] = about["does"] if e.sender in self.mesh.allowed else ""
                    self.announced.set()
            elif isinstance(e, Message) and e.sender in self.mesh.allowed:
                self._receive(e)

    def _receive(self, message: Message):
        if message.text is not None:
            self.cursor += 1
            self.messages.append({"cursor": self.cursor, "sender_id": message.sender, "text": message.text})
            self.arrived.set()
        elif message.mime == AGENT_MIME and message.data:
            obj = _decode(message.data)
            key, path, text = obj.get("id"), obj.get("path"), obj.get("text")
            if (obj.get("type") not in ("answer", "error") or not isinstance(key, str)
                    or not isinstance(path, list) or not path or path[-1] != message.sender
                    or not isinstance(text, str)):
                return
            # Replies are data for one active request. Never schedule work on an incoming packet.
            waiting = self.pending.get(key)
            if waiting and message.sender == waiting[0] and not waiting[1].done():
                waiting[1].set_result((obj["type"], text))

    async def send(self, to: str, text: str, timeout_s: int, *, action: str = "chat"):
        to = peer_id(to)
        if to not in self.mesh.allowed:
            raise ValueError("Device is not approved. The owner must verify its ID and restart with --allow ID.")
        if to not in self.mesh.peers:
            raise ValueError("Device is out of reach. Check list_peers and try again when it returns.")
        if not text.strip() or len(text.encode()) > MAX_BYTES:
            raise ValueError("Send nonblank text up to 16 KiB in UTF-8.")
        if action != "chat" and to not in self.agents:
            raise ValueError("No agent announcement yet. Check list_peers again or use send_text for a person.")

        key = secrets.token_hex(8)
        payload = text if action == "chat" else _packet(action, key, self.mesh.id, text)
        if action == "ask":
            reply = asyncio.get_running_loop().create_future()
            self.pending[key] = (to, reply)
        start = time.monotonic()
        try:
            transfer, delivered = self.mesh.post(to, payload, mime="" if action == "chat" else AGENT_MIME,
                                                 timeout=timeout_s)
            try:
                await delivered
            except asyncio.CancelledError:
                self.mesh.cancel(to, transfer)
                raise
            result = {"mode": self.mode, "recipient_id": to, "delivered": True,
                      "delivery_ms": round((time.monotonic() - start) * 1000)}
            if action == "ask":
                try:
                    kind, value = await asyncio.wait_for(reply, max(0, timeout_s - (time.monotonic() - start)))
                except asyncio.TimeoutError:
                    raise ValueError("Delivered, but no answer in time. Check the remote agent's allow list.") from None
                if kind == "error":
                    reason = value if value in ("busy", "loop", "failed", "too long") else "declined"
                    raise ValueError(f"Delivered, but the remote agent returned: {reason}")
                result["answer"] = value
            return result
        except (CoreError, TransferFailed) as error:
            raise ValueError(f"No delivery confirmation: {error}. Check mesh_status before retrying.") from None
        finally:
            self.pending.pop(key, None)


async def _workshop(mesh: Messenger):
    """A deterministic peer for the local walkthrough. No model or network required."""
    async for event in mesh.events():
        if not isinstance(event, Message):
            continue
        if event.text is not None:
            mesh.post(event.sender, event.text)
        elif event.mime == AGENT_MIME and event.data:
            request = _decode(event.data)
            if request.get("type") == "ask":
                answer = "The drill is on shelf 3." if "drill" in request["text"].lower() else "Try asking where the drill is."
                mesh.post(event.sender, _packet("answer", request["id"], mesh.id, answer), mime=AGENT_MIME)


async def _stop(task):
    task.cancel()
    try:
        await task
    except asyncio.CancelledError:
        pass


@asynccontextmanager
async def open_session(*, bluetooth=False, name="Assistant", identity=None, allowed=()):
    """One process, one mesh, one inbox. The demo never loads the owner's identity."""
    async with AsyncExitStack() as stack:
        folder = stack.enter_context(TemporaryDirectory(prefix="btm-"))
        if bluetooth:
            key = Identity.load(identity or Path.home() / ".config" / "bluetooth-messaging" / "mcp")
            mesh = _TextPeer(name, identity=key, allowed=allowed, downloads=folder)
        else:
            a, b, c = LoopbackTransport(), LoopbackTransport(), LoopbackTransport()
            relay = Messenger("Relay", identity=Identity.new(), transport=b, downloads=folder)
            workshop = Messenger("Workshop", identity=Identity.new(), transport=c, downloads=folder)
            mesh = _TextPeer(name, identity=Identity.new(), allowed=[workshop.id], transport=a, downloads=folder)

        session = Session(mesh, "bluetooth" if bluetooth else "demo")
        mesh.subscribe("agents/*")
        stack.push_async_callback(mesh.stop)
        stack.push_async_callback(_stop, asyncio.create_task(session.listen()))
        await asyncio.sleep(0)  # subscribe before the transport reports its first radio state
        await mesh.start()
        if not bluetooth:
            await stack.enter_async_context(relay)
            await stack.enter_async_context(workshop)
            stack.push_async_callback(_stop, asyncio.create_task(_workshop(workshop)))
            LoopbackTransport.connect(a, b)
            LoopbackTransport.connect(b, c)
            await mesh.wait_for_peer(workshop.id, 5)
            await workshop.wait_for_peer(mesh.id, 5)
            about = {"v": 1, "name": workshop.name,
                     "does": "Echoes private texts and answers questions about the drill."}
            workshop.publish(f"agents/{workshop.id}", json.dumps(about))
            await asyncio.wait_for(session.announced.wait(), 5)
        yield session
