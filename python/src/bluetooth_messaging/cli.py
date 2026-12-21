"""bluetooth-messaging: a command-line peer."""
from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import platform
import signal
import sys
import time
from pathlib import Path

from . import (BluetoothState, Datagram, Delivered, Failed, Identity, Message, Messenger, Offer, OtherVersion, PassedOn, PeerDown, PeerUp,
               PeerUpdated, Progress, Published, Secured, TransferFailed)
from . import __version__
from .messenger import default_transport


BENCH = "application/x-benchmark"  # receivers discard this


def clean(s: str) -> str:
    """Remote text must not be able to control the terminal."""
    return "".join(c if c.isprintable() or c == "\n" else "?" for c in s)


def say(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


async def watch_links(mesh: Messenger) -> None:
    while True:
        await asyncio.sleep(10)
        for line in mesh.describe_links():
            say("  " + clean(line))


async def listen(mesh: Messenger, a) -> None:
    for t in a.subscribe or ["**"]:
        mesh.subscribe(t)

    def who(i):
        return clean(mesh.peers[i].name) if i in mesh.peers else i[:8]

    async def reply(m):
        try:
            await mesh.send(m.sender, f"You said: {m.text}" if m.text is not None else m.path or m.data, mime=m.mime if m.text is None else "", name=m.name if m.text is None else "")
        except TransferFailed as e:
            say(f"reply to {who(m.sender)} failed: {e}")

    tasks = set()
    if a.verbose:
        tasks.add(asyncio.create_task(watch_links(mesh)))
    async for e in mesh.events():
        if isinstance(e, BluetoothState):
            say(f"Bluetooth: {e.state}")
        elif isinstance(e, OtherVersion):
            say(f"a device is near that speaks protocol version {e.version}, which we do not: update it or this program")
        elif isinstance(e, PeerUp):
            say(f"+ {clean(e.peer.name)}  {e.peer.id}  {'direct' if not e.peer.hops else f'{e.peer.hops} hop(s)'}")
        elif isinstance(e, PeerUpdated) and a.verbose:
            say(f"~ {clean(e.peer.name)}  {e.peer.hops} hop(s)")
        elif isinstance(e, PeerDown):
            say(f"- {e.peer_id}")
        elif isinstance(e, Secured):
            say(f"  encrypted session with {who(e.peer_id)}")
        elif isinstance(e, Message):
            say(f"{who(e.sender)}: {clean(e.text) if e.text is not None else f'[{e.mime} {clean(e.name)}, {e.size} bytes] {e.path or chr(40) + str(len(e.data or bytes())) + chr(41)}'}")
            if a.echo and e.mime != BENCH:
                t = asyncio.create_task(reply(e))
                tasks.add(t)
                t.add_done_callback(tasks.discard)
        elif isinstance(e, Offer):
            say(f"{who(e.sender)} sends {clean(e.name) or 'a file'} ({e.size} bytes){'' if e.accepted else ': too large, rejected'}")
            if not e.accepted:
                mesh.reject(e)
        elif isinstance(e, Published):
            say(f"[{clean(e.topic)}] {clean(e.sender_name)}: {clean(e.data.decode('utf-8', 'replace'))}")
        elif isinstance(e, Datagram):
            say(f"{who(e.sender)} datagram: {e.data.hex()}")
        elif isinstance(e, Failed):
            say(f"transfer with {who(e.peer_id)} failed: {e.reason}")
        elif isinstance(e, Delivered) and a.verbose:
            say(f"delivered to {who(e.peer_id)}")


async def send(mesh: Messenger, a) -> None:
    peer = await mesh.wait_for_peer(a.peer, a.timeout)
    say(f"found {clean(peer.name)} ({'direct' if not peer.hops else f'{peer.hops} hop(s)'})")
    content = Path(a.file) if a.file else a.text
    size = content.stat().st_size if a.file else len(content.encode())
    start = time.monotonic()

    async def show():
        last = 0.0
        async for e in mesh.events():
            if isinstance(e, Progress) and e.outgoing and time.monotonic() - last > 1:
                last = time.monotonic()
                say(f"{100 * e.done // e.size}%  {e.done / (last - start) / 1000:.0f} KB/s")

    t = asyncio.create_task(show())
    try:
        await mesh.send(peer.id, content, timeout=a.timeout)
    finally:
        t.cancel()
    s = time.monotonic() - start
    say(f"delivered {size} bytes in {s:.2f} s ({size / s / 1000:.1f} KB/s)")


async def bench(mesh: Messenger, a) -> None:
    peer = await mesh.wait_for_peer(a.peer, a.timeout)
    say(f"found {clean(peer.name)} ({'direct' if not peer.hops else f'{peer.hops} hop(s)'})")
    await mesh.send(peer.id, b"warm-up", mime=BENCH, timeout=a.timeout)
    for _ in range(a.repeat):
        start = time.monotonic()
        await mesh.send(peer.id, os.urandom(a.size * 1000), mime=BENCH, timeout=a.timeout)
        s = time.monotonic() - start
        say(f"{a.size} KB in {s:.1f} s = {a.size / s:.1f} KB/s")


async def publish(mesh: Messenger, a) -> None:
    await asyncio.sleep(a.wait)
    if not mesh.peers:
        raise TransferFailed("nobody is in range")
    n = mesh.publish(a.topic, a.text, urgent=a.urgent)

    async def later():
        nonlocal n
        async for e in mesh.events():
            if isinstance(e, PassedOn) and e.publication == mesh.last_publication:
                n = e.neighbors
    t = asyncio.create_task(later())
    await asyncio.sleep(1 if n else 10)  # perhaps a neighbour has not shown itself yet
    t.cancel()
    say(f"passed to {n} neighbour(s); {len(mesh.peers)} device(s) in the network")


async def run(a) -> int:
    transport = default_transport(central=a.role != "peripheral", peripheral=a.role != "central")
    mesh = Messenger(a.name, identity=Identity.load(a.identity), downloads=a.downloads, relay=not a.no_relay, transport=transport)
    task = asyncio.create_task(a.go(mesh, a))
    for s in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(s, task.cancel)
    say(f"{a.name}  {mesh.id}")
    await mesh.start()
    try:
        await task
    except asyncio.CancelledError:
        pass
    except (TransferFailed, TimeoutError) as e:
        say(f"not sent: {e or 'the peer did not show up in time'}")
        return 1
    finally:
        if a.verbose:
            say(mesh.stats())
        await mesh.stop()
    return 0


async def demo(text: str) -> dict:
    """Exercise the installed native core without opening the radio or loading a saved identity."""
    from .bridge import open_session

    async with open_session(name="Ada") as session:
        target = next(p for p in await session.peers() if p["allowed"])
        receipt = await session.send(target["id"], text, 5)
        inbox = await session.inbox(after=0, limit=1, wait_s=5)
        if target["relays"] != 1 or not inbox["messages"] or inbox["messages"][0]["text"] != text:
            raise RuntimeError("The relay did not return the expected message.")
        return {**receipt, "route": ["Ada", "Relay", target["name"]], "echo": text}


def local_check(a) -> int:
    from importlib.metadata import PackageNotFoundError, version

    try:
        result = asyncio.run(demo(a.text))
    except (ValueError, RuntimeError, asyncio.TimeoutError) as error:
        detail = str(error) or "The simulated devices did not connect in time."
        print(json.dumps({"error": detail}) if a.json else detail, file=sys.stdout if a.json else sys.stderr)
        return 1
    if a.command == "doctor":
        try:
            sdk = version("mcp")
        except PackageNotFoundError:
            sdk = None
        result = {"version": __version__, "python": platform.python_version(), "platform": platform.system(),
                  "mcp": sdk, "loopback": "passed", "radio": "untested"}
        if not a.json:
            print(f"Bluetooth Messaging {__version__} · Python {result['python']} · {result['platform']}")
            print("Native core and two-hop delivery: passed")
            print("MCP SDK:", sdk or "optional, install with pip install './python[mcp]' from the repository")
            print("Bluetooth radio: untested (no scan or permission request)")
    elif not a.json:
        print(" → ".join(result["route"]))
        print("Workshop echoed:", clean(result["echo"]))
        print("Delivery confirmed through one relay. All three devices ran locally without Bluetooth.")
    if a.json:
        print(json.dumps(result))
    return 0


def mcp_config(a) -> str:
    """Produce a command that works from the MCP host's own working directory."""
    launcher = os.environ.get("BTM_LAUNCHER")
    command, args = (launcher, []) if launcher else (sys.executable, ["-m", "bluetooth_messaging"])
    if a.name:
        args += ["--name", a.name]
    if a.identity:
        args += ["--identity", str(Path(a.identity).expanduser().absolute())]
    args.append("mcp")
    if a.bluetooth:
        args.append("--bluetooth")
    for device in a.allow:
        args += ["--allow", device]
    uv = os.environ.get("BTM_UV") if launcher else None
    if a.print_config == "toml":
        lines = ["[mcp_servers.bluetooth_messaging]", f"command = {json.dumps(command, ensure_ascii=False)}",
                 f"args = {json.dumps(args, ensure_ascii=False)}"]
        if uv:
            lines.append("env = { BTM_UV = " + json.dumps(uv, ensure_ascii=False) + " }")
        return "\n".join(lines)
    config = {"command": command, "args": args}
    if uv:
        config["env"] = {"BTM_UV": uv}
    return json.dumps({"mcpServers": {"bluetooth_messaging": config}}, indent=2)


def serve_mcp(a, parser) -> None:
    from .bridge import peer_id

    if not a.bluetooth and (a.allow or a.identity):
        parser.error("Use --bluetooth for real IDs. The local demo uses temporary identities.")
    try:
        a.allow = [peer_id(device) for device in a.allow]
    except ValueError as error:
        parser.error(str(error))
    if a.name and (len(a.name.encode()) > 32 or not a.name.strip()):
        parser.error("Use a nonblank name up to 32 UTF-8 bytes.")
    try:
        from .mcp_server import build_server, check_server
    except ModuleNotFoundError as error:
        if error.name != "mcp":
            raise
        parser.error("Install the MCP extra with pip install './python[mcp]' from the repository, or run ./btm mcp")
    if a.check:
        if a.bluetooth:
            parser.error("--check uses only simulated devices. Omit --bluetooth.")
        print(json.dumps(asyncio.run(asyncio.wait_for(check_server(), 25)), indent=2))
        return
    if a.print_config:
        print(mcp_config(a))
        return
    build_server(bluetooth=a.bluetooth, allowed=a.allow, identity=a.identity, name=a.name or "Assistant").run(transport="stdio")


def main() -> None:
    p = argparse.ArgumentParser(prog="bluetooth-messaging", description="Encrypted messages over a Bluetooth mesh.",
                                epilog="Start without a radio: demo, doctor or mcp --check. See https://cagataycali.github.io/bluetooth-messaging/docs/mcp.html")
    p.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    p.add_argument("--name", help="shown to other peers (MCP defaults to Assistant)")
    p.add_argument("--identity", help="private key file (MCP uses a separate identity by default)")
    p.add_argument("--downloads", default=str(Path.home() / "Downloads" / "bluetooth-messaging"))
    p.add_argument("--no-relay", action="store_true", help="do not forward packets for others")
    p.add_argument("--role", choices=["both", "central", "peripheral"], default="both", help="only connect, or only accept connections. Phones may not find a Mac that only accepts: use both")
    p.add_argument("-v", "--verbose", action="store_true")
    sub = p.add_subparsers(dest="command", required=True)
    s = sub.add_parser("demo", help="send a message through a local relay without Bluetooth")
    s.add_argument("text", nargs="?", default="Meet at the lake?")
    s.add_argument("--json", action="store_true", help="print a machine-readable receipt")
    s = sub.add_parser("doctor", help="check the installation and run a local round trip")
    s.set_defaults(text="check")
    s.add_argument("--json", action="store_true")
    s = sub.add_parser("mcp", help="run a local MCP server over stdio (demo by default)")
    s.add_argument("--bluetooth", action="store_true", help="use real Bluetooth instead of virtual peers")
    s.add_argument("--allow", action="append", default=[], metavar="ID", help="allow chats and agent calls with this verified full ID (repeatable)")
    output = s.add_mutually_exclusive_group()
    output.add_argument("--check", action="store_true", help="verify a local MCP client, server, relay and agent end to end")
    output.add_argument("--print-config", choices=["json", "toml"], help="print client configuration and exit")
    s = sub.add_parser("id", help="print this computer's address")
    s.set_defaults(go=None)
    s = sub.add_parser("listen", help="show peers and messages, and relay for others")
    s.add_argument("--echo", action="store_true", help="answer every message with a copy")
    s.add_argument("--subscribe", action="append", metavar="PATTERN", help="topics to show (default: all)")
    s.set_defaults(go=listen)
    s = sub.add_parser("send", help="send text or a file and wait for the confirmation")
    s.add_argument("peer", help="name, ID or ID prefix")
    g = s.add_mutually_exclusive_group(required=True)
    g.add_argument("text", nargs="?")
    g.add_argument("--file")
    s.add_argument("--timeout", type=float, default=120)
    s.set_defaults(go=send)
    s = sub.add_parser("bench", help="measure the transfer speed to a peer")
    s.add_argument("peer")
    s.add_argument("--size", type=int, default=200, help="KB")
    s.add_argument("--repeat", type=int, default=2)
    s.add_argument("--timeout", type=float, default=120)
    s.set_defaults(go=bench)
    s = sub.add_parser("publish", help="publish to everyone; the phone app shows topic chat/public")
    s.add_argument("topic")
    s.add_argument("text")
    s.add_argument("--wait", type=float, default=10, help="seconds to look for peers first")
    s.add_argument("--urgent", action="store_true", help="a call for help: overtakes everything else")
    s.set_defaults(go=publish)
    if len(sys.argv) == 1:
        p.print_help()
        return
    a = p.parse_args()
    if a.command in ("demo", "doctor"):
        sys.exit(local_check(a))
    if a.command == "mcp":
        serve_mcp(a, p)
        return
    a.name = a.name or platform.node().split(".")[0] or "computer"
    logging.basicConfig(level=logging.DEBUG if a.verbose else logging.WARNING, format="%(message)s")
    logging.getLogger("dbus_fast").setLevel(logging.WARNING)
    if a.go is None:
        print(Identity.load(a.identity).id)
        return
    sys.exit(asyncio.run(run(a)))
