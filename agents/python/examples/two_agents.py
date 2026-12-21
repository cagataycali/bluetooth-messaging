"""Two agents in one program, to see it work without Bluetooth and without internet. Needs Ollama (https://ollama.com) with a model:
python two_agents.py qwen3:1.7b"""
import logging
import sys

from bluetooth_messaging import Identity
from bluetooth_messaging.loopback import LoopbackTransport
from strands import Agent
from strands.models.ollama import OllamaModel
from strands_bluetooth_messaging import BluetoothMesh

logging.basicConfig(level=logging.ERROR, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")
logging.getLogger("strands_bluetooth_messaging").setLevel(logging.INFO)


class InRange(LoopbackTransport):
    """Takes the place of Bluetooth: in range of the other one as soon as both have started."""

    def __init__(self, other=None):
        super().__init__()
        self.other = other

    async def start(self, host):
        await super().start(host)
        if self.other:
            LoopbackTransport.connect(self.other, self)


def agent(mesh, about):
    # A small model sometimes never stops writing, so there is a limit.
    model = OllamaModel("http://localhost:11434", model_id=sys.argv[1], options={"num_ctx": 8192, "num_predict": 2048})
    # It also has to be told when not to use the tool.
    return Agent(model=model, tools=[mesh.tool], callback_handler=None, system_prompt=(
        f"You are the agent \"{mesh.name}\". {about}\nOther agents nearby are reached only with the tool bluetooth_messaging. "
        "Use it when the request needs them, and answer from what you know otherwise. Answer briefly."))


radio = InRange()
kitchen = BluetoothMesh("Kitchen", identity=Identity.new(), transport=radio)
workshop = BluetoothMesh("Workshop", allow=[kitchen.id], identity=Identity.new(), transport=InRange(radio))
kitchen.start(agent(kitchen, "You help in the kitchen."))
workshop.start(agent(workshop, "You look after the workshop. The drill is on shelf 3."))

print(kitchen.run("Ask the Workshop agent where the drill is."))
kitchen.stop()
workshop.stop()
