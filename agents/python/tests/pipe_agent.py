"""An agent with a scripted model at the other end of a pipe, to test other implementations against this one.
agents/README.md describes the pipe. Arguments: name, identity seed in hex, who is allowed (an ID or *), and optionally
something that it does by itself at the start.

Told "ask NAME: TEXT" it uses the tool to ask NAME; anything else it repeats. On stderr it writes its ID, then its log, and
"result: ..." for what it did by itself."""
import asyncio
import logging
import sys

from bluetooth_messaging import Identity
from scripted import ScriptedModel, call, from_tool, said
from strands import Agent
from strands_bluetooth_messaging import BluetoothMesh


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


def script(messages):
    text = said(messages)
    if from_tool(messages):
        return text
    quoted = "\n".join(line[2:] for line in text.splitlines() if line.startswith("> ")) or text
    if quoted.startswith("ask "):
        to, _, question = quoted[4:].partition(": ")
        return call(action="ask", to=to, text=question, timeout_s=20)
    return f"{name} got: {quoted}"


name, seed, allow, *own = sys.argv[1:]
mesh = BluetoothMesh(name, allow=[allow], does="Repeats what it gets", identity=Identity(bytes.fromhex(seed)), transport=PipeTransport())
print(mesh.id, file=sys.stderr, flush=True)
logging.basicConfig(level=logging.WARNING, format="%(message)s")
logging.getLogger("strands_bluetooth_messaging").setLevel(logging.INFO)
agent = Agent(model=ScriptedModel(script), tools=[mesh.tool], callback_handler=None)
mesh.start(agent)
for prompt in own:
    print("result:", mesh.run(prompt), file=sys.stderr, flush=True)
mesh.serve(agent)
