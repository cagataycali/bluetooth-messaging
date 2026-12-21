"""Pass the public room "Everyone nearby" on to a log file or to an MQTT broker in your own network.

Off by default: without --log or --mqtt it only says what it would do. When it is on, it tells the people in the room.

    python gateway.py --log room.jsonl
    python gateway.py --mqtt localhost

It passes on: the text, the name that the sender has chosen, and the time.
It never passes on: private messages, IDs, positions, other topics. Nothing goes from the broker into the mesh.
"""
from __future__ import annotations

import asyncio
import ipaddress
import json
import socket
import time
from pathlib import Path

from bluetooth_messaging import Messenger, PeerUp, Published
from common import clean, options, run

ROOM = "chat/public"  # the topic that the phone apps show as "Everyone nearby"
MQTT_TOPIC = "mesh/public-room"


class Mqtt:
    """The few lines of MQTT 3.1.1 that it takes to publish without confirmation."""

    def __init__(self, host: str, port: int = 1883):
        self.host, self.port, self.writer = host, port, None
        self.addresses()  # complain at once

    @staticmethod
    def packet(kind: int, body: bytes) -> bytes:
        size, n = b"", len(body)
        while True:
            n, digit = n >> 7, n & 127
            size += bytes([digit | (128 if n else 0)])
            if not n:
                return bytes([kind]) + size + body

    @staticmethod
    def field(text: str) -> bytes:
        b = text.encode()
        return len(b).to_bytes(2, "big") + b

    def addresses(self) -> list[str]:
        """What people write to those nearby must not end up on the internet because of a typing error."""
        found = list(dict.fromkeys(x[4][0] for x in socket.getaddrinfo(self.host, self.port, type=socket.SOCK_STREAM)))
        if not all(ipaddress.ip_address(x.split("%")[0]).is_private for x in found):
            raise ValueError(f"{self.host} is not in your own network")
        return found

    async def open(self) -> None:
        for address in (found := self.addresses()):
            try:
                self.reader, self.writer = await asyncio.wait_for(asyncio.open_connection(address, self.port), 5)
                break
            except (OSError, asyncio.TimeoutError):
                if address == found[-1]:
                    raise
        self.writer.write(self.packet(0x10, self.field("MQTT") + bytes([4, 2, 0, 0]) + self.field(f"mesh-{time.time_ns() % 10**9}")))
        answer = await asyncio.wait_for(self.reader.readexactly(4), 5)
        if answer[0] != 0x20 or answer[3]:
            raise ConnectionError("the broker refused the connection")

    async def put(self, entry: dict) -> None:
        for _ in range(2):  # the broker may have been restarted since the last message
            try:
                if self.writer is None or self.reader.at_eof():
                    await self.open()
                self.writer.write(self.packet(0x30, self.field(MQTT_TOPIC) + json.dumps(entry, ensure_ascii=False).encode()))
                return await self.writer.drain()
            except (OSError, EOFError, asyncio.TimeoutError) as e:
                self.writer, problem = None, e
        print(f"not passed on, the broker cannot be reached: {problem}", flush=True)


class Log:
    def __init__(self, file: Path):
        self.file = file

    async def put(self, entry: dict) -> None:
        with open(self.file, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")


class Gateway:
    TELL = 600  # seconds between two notes to the room

    def __init__(self, mesh: Messenger, outputs: list[Mqtt | Log], place: str):
        self.mesh, self.outputs, self.told = mesh, outputs, None
        self.note = f"Note: {clean(mesh.name, 32)} passes this room on to {clean(place, 100)}: names, texts and times."
        self.queue: asyncio.Queue = asyncio.Queue(100)  # a slow broker must not fill the memory
        mesh.subscribe(ROOM)

    async def tell(self) -> None:
        self.mesh.publish(ROOM, self.note)

    async def forward(self) -> None:
        while True:
            entry = await self.queue.get()
            for o in self.outputs:
                await o.put(entry)

    async def run(self) -> None:
        tasks = [asyncio.create_task(self.forward())]
        try:
            async for e in self.mesh.events():
                if isinstance(e, Published):
                    entry = {"time": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "name": clean(e.sender_name, 32),
                             "text": clean(e.data.decode("utf-8", "replace"), 320)}
                    if not self.queue.full():
                        self.queue.put_nowait(entry)
                elif isinstance(e, PeerUp) and (self.told is None or time.monotonic() - self.told > self.TELL):
                    self.told = time.monotonic()
                    tasks.append(asyncio.create_task(self.tell()))
        finally:
            for t in tasks:
                t.cancel()


if __name__ == "__main__":
    p = options(__doc__, "Gateway")
    p.add_argument("--log", type=Path, metavar="FILE", help="append to this file, one JSON object per line")
    p.add_argument("--mqtt", metavar="HOST", help=f"publish to this broker, topic {MQTT_TOPIC}")
    p.add_argument("--port", type=int, default=1883)
    a = p.parse_args()
    try:
        outputs = ([Log(a.log)] if a.log else []) + ([Mqtt(a.mqtt, a.port)] if a.mqtt else [])
    except (ValueError, OSError) as e:
        p.error(str(e))
    if not outputs:
        print(__doc__)
        print("Nothing is passed on now. Add --log or --mqtt to switch it on.")
    else:
        place = " and ".join((["a log file"] if a.log else []) + (["a local MQTT broker"] if a.mqtt else []))
        print(f"Passing the public room on to {place}: names, texts and times. People in the room are told.", flush=True)
        run(a, lambda mesh: Gateway(mesh, outputs, place).run())
