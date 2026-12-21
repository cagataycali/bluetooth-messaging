"""The Python package as a peer on stdin and stdout, started by python.rs. Each frame follows its length: two bytes, low one first.

It answers every message with a copy, and publishes what it publishes in upper case on the topic echo/<topic>."""
import asyncio
import sys
import tempfile

from bluetooth_messaging import Identity, Message, Messenger, Published


class StdioTransport:
    async def start(self, host):
        self.host, loop = host, asyncio.get_running_loop()
        reader = asyncio.StreamReader()
        await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
        self.writer, _ = await loop.connect_write_pipe(asyncio.Protocol, sys.stdout)
        self.link = host.link_up(initiator=False, mtu=512)
        self.task = asyncio.create_task(self.read(reader))

    async def read(self, reader):
        try:
            while True:
                n = int.from_bytes(await reader.readexactly(2), "little")
                self.host.received(self.link, await reader.readexactly(n))
        except asyncio.IncompleteReadError:
            self.host.link_down(self.link)

    async def stop(self):
        self.task.cancel()

    def flush(self, link):
        while f := self.host.next_frame(link):
            self.writer.write(len(f).to_bytes(2, "little") + f)

    def close(self, link): ...
    def identified(self, link, peer_id): ...


async def main():
    transport = StdioTransport()
    mesh = Messenger("Python", identity=Identity.new(), transport=transport, downloads=tempfile.mkdtemp())
    mesh.subscribe("say/*")
    async with mesh:
        async def echo():
            async for e in mesh.events():
                if isinstance(e, Message):
                    mesh.post(e.sender, e.text or e.path or e.data, mime=e.mime, name=e.name)
                elif isinstance(e, Published):
                    mesh.publish("echo/" + e.topic, e.data.upper())

        task = asyncio.create_task(echo())
        await transport.task  # until the Rust side is gone
        task.cancel()


if __name__ == "__main__":
    asyncio.run(main())
