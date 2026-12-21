"""The smallest agent in the mesh. Needs the ID of a peer that may ask it: python workshop.py <ID>"""
import logging
import sys

from strands import Agent
from strands_bluetooth_messaging import BluetoothMesh

logging.basicConfig(format="%(asctime)s %(message)s", datefmt="%H:%M:%S")
logging.getLogger("strands_bluetooth_messaging").setLevel(logging.INFO)

mesh = BluetoothMesh(name="Workshop", allow=sys.argv[1:], does="Knows what is in the workshop")
print("My ID, for the allow list of the others:", mesh.id)

# Without model= the SDK uses Amazon Bedrock. Without internet, use a model on this machine:
#     from strands.models.ollama import OllamaModel
#     model = OllamaModel("http://localhost:11434", model_id="qwen3:1.7b", options={"num_predict": 2048})
agent = Agent(tools=[mesh.tool], system_prompt="You look after the workshop. The drill is on shelf 3. Answer briefly.")

# Every tool you add here can be used by everybody on the allow list, in the words they choose.
mesh.serve(agent)
