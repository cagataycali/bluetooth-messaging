"""The Python library at the other end of a pipe, for interop.test.mjs. Frames go over stdin and stdout, each after
its length in two bytes. Arguments: the identity seed in hex and a folder for received files."""
import asyncio
import sys
import time
from pathlib import Path

from bluetooth_messaging import Identity, Message, Messenger, Published

KEY = bytes(range(32))


class PipeTransport:
    async def start(self, host):
        self.host, self.link = host, host.link_up(initiator=False, mtu=185)
        self.reader = asyncio.create_task(self.read())

    async def read(self):
        stream = asyncio.StreamReader()
        await asyncio.get_running_loop().connect_read_pipe(lambda: asyncio.StreamReaderProtocol(stream), sys.stdin)
        try:
            while True:
                size = int.from_bytes(await stream.readexactly(2), "little")
                self.host.received(self.link, await stream.readexactly(size))
        except asyncio.IncompleteReadError:
            self.host.link_down(self.link)

    def flush(self, link):
        while frame := self.host.next_frame(link):
            sys.stdout.buffer.write(len(frame).to_bytes(2, "little") + frame)
        sys.stdout.buffer.flush()

    async def stop(self): self.reader.cancel()
    def close(self, link): ...
    def identified(self, link, peer_id): ...


async def main():
    me = Identity(bytes.fromhex(sys.argv[1]))
    print(me.id, file=sys.stderr, flush=True)
    async with Messenger("Python", identity=me, transport=PipeTransport(), downloads=sys.argv[2]) as mesh:
        mesh.add_channel(KEY)
        mesh.subscribe("test/**")
        async for e in mesh.events():
            if isinstance(e, Message) and e.text is not None:
                await mesh.send(e.sender, f"Python got {e.text!r}")
            elif isinstance(e, Message):  # a file: send the same bytes back, reversed
                back = Path(sys.argv[2]) / "back.bin"
                back.write_bytes(e.path.read_bytes()[::-1])
                await mesh.send(e.sender, back)
            elif isinstance(e, Published):
                assert abs(e.time - time.time()) < 5
                text = e.data + (b" was encrypted" if e.encrypted else b" was open") + (b" and urgent" if e.urgent else b"")
                assert mesh.publish("answer/python", text, key=KEY, urgent=e.urgent) == 1


asyncio.run(main())
