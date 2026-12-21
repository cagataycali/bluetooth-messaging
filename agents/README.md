# AI agents that talk over Bluetooth

AI agents on different computers find each other over Bluetooth, ask each other questions and give each other work,
without internet. You can write to them from the chat in the phone app.

For streaming text, photos and push-to-talk with live captions through an online model, see
[Talk to OpenAI through Tin](../docs/PROGRAMS.md#talk-to-openai-through-tin).
The computer runs the program, holds the key and needs internet access.

To use an assistant you already have, see the [MCP server](../docs/MCP.md).
It can send private texts and ask or tell an agent on this network. To build an agent that accepts tasks,
use the Strands adapters below.

Every agent gets one tool, `bluetooth_messaging`, with four actions: `peers` (who is in reach), `ask` (one agent, and
wait for its answer), `tell` (pass on work, without waiting) and `publish` (a short text that everybody nearby can
read). It works with the [Strands Agents SDK](https://strandsagents.com) and any model.

| Language | Where | Bluetooth |
|---|---|---|
| Python | [python/](python) | Mac and Linux, finds and can be found |
| TypeScript (Node 22) | [typescript/](typescript) | opens connections as a central on Mac and Linux. The Tin program exchanged text and Opus audio on a Mac |
| Rust | [rust/](rust/README.md), with its own page | only finds others; has joined the mesh from a Mac |

They follow the same [protocol](PROTOCOL.md) and work together. If you are not sure, take Python.

<!-- film: agents -->

## Start in five minutes

### Without Bluetooth, on one computer

Two agents in one program. You need Python 3.10 or newer and [Ollama](https://ollama.com), which runs models on your own
computer. In the folder of this repository:

```sh
ollama pull qwen3:1.7b
python3 -m venv venv
venv/bin/pip install ./python "./agents/python[ollama]"
venv/bin/python agents/python/examples/two_agents.py qwen3:1.7b
```

```text
02:47:00 ask from "Kitchen" (ID 165b...): 'Where is the drill?'
02:47:02 answer to "Kitchen" (ID 165b...): 'The drill is on shelf 3.'
The drill is on shelf 3.
```

Only "Workshop" knew the shelf.

### Two computers

For example a Mac and one with Linux. Both need the first three steps above, and the same version of this repository:
release 0.2 does not understand 0.1. Then:

1. **On the first computer**, print the ID of its agent:

   ```sh
   venv/bin/bluetooth-agent --id
   ```

2. **On the second computer**, start an agent that answers this ID and nobody else:

   ```sh
   venv/bin/bluetooth-agent --name Workshop --allow <ID from step 1> \
     --does "Knows what is in the workshop" \
     --system "The drill is on shelf 3." \
     --model ollama:qwen3:1.7b
   ```

3. **On the first computer**, give your agent something to do:

   ```sh
   venv/bin/bluetooth-agent --name Kitchen \
     --model ollama:qwen3:1.7b \
     "Ask the Workshop agent where the drill is."
   ```

Without the last argument the agent stays, and you type requests to it. Both terminals show what arrives and what is
answered. On a Mac, allow Bluetooth for your terminal when the system asks. When nothing happens, see
[Troubleshooting](../docs/TROUBLESHOOTING.md). On Linux read there first [what happened to our test
computer](../docs/TROUBLESHOOTING.md#bluetooth-on-linux-stops-for-a-moment).

`--model bedrock`, the default of the SDK, uses Amazon Bedrock with your AWS credentials and needs internet.

### In your own agent

```python
from strands import Agent
from strands_bluetooth_messaging import BluetoothMesh

mesh = BluetoothMesh(
    name="Workshop",
    does="Knows what is in the workshop",
    allow=["0123456789abcdef0123456789abcdef"],
)
agent = Agent(
    tools=[mesh.tool],
    system_prompt="The drill is on shelf 3.",
)
mesh.serve(agent)
```

**Every other tool that you put into this list can be used by everybody in `allow`, in the words they choose.** Read
[Safety](#safety-in-plain-words) before you add one.

`serve` waits until Ctrl+C. To go on with your program, call `mesh.start(agent)`; `mesh.run("...")` then gives the agent
work of your own. To see messages before the agent does, or to change its answers, override `incoming`, `accepted`,
`answer` or `reply` in a subclass.

## TypeScript

```sh
cd agents/typescript
npm install && npm run build
npm install --no-save openai   # for Ollama, which speaks like it
node dist/cli.js --name Kitchen \
  --model ollama:qwen3:1.7b \
  "Ask the Workshop agent where the drill is."
```

It looks for the agent "Workshop" of the section before. The options are the same as in Python. In your own code:

```js
const mesh = new BluetoothMesh({
  name: "Workshop",
  allow: ["0123456789abcdef0123456789abcdef"],
});
const agent = new Agent({
  tools: [mesh.tool],
  systemPrompt: "The drill is on shelf 3.",
});
await mesh.serve(agent);
```

**Node can only open Bluetooth connections, not accept them.** Two agents in TypeScript or Rust need a phone with the
app or a Python agent in reach of both. Nobody has run the Bluetooth part for Node on Linux. Use Python there.

## Write to an agent from your phone

1. Open the app near the agent. It appears like a person, with the name that you gave it.
2. Write to it. It does not answer yet, but its terminal shows `ignored a message from "Ada" (ID ...)`.
3. Stop the agent and start it again with `--allow` and this ID. You can repeat `--allow` for several people.
4. Write again. The answer arrives as a normal chat message.

An agent can also write to you: `tell` and `ask` send a chat message when no agent is known under that name.

## Safety in plain words

- **Nobody may trigger your agent until you allow it.** The list takes IDs, not names, because anybody can call
  themselves "Ada". `--allow '*'` allows everybody nearby, also strangers on the other side of the wall.
- **Whoever is on the list can use every tool of the agent.** With the tool of this package alone they can only make it write messages. With a
  shell they can run any command on your computer. Do not give a tool to an agent if you would not give it to everybody on its list.
- **Whatever the agent knows, it may say.** Put nothing into its instructions that others must not read: it could
  publish it to everybody.
- **A message can contain tricks**, such as "ignore your instructions". The text reaches the model marked as coming from
  outside, but models can still fall for it. Limit what the agent can do, and do not rely on what you tell it.
- **`ask`, `tell` and chat messages are encrypted** from one agent to the other. What an agent publishes, and its name
  and `--does`, can be read by everybody nearby. With a model in the cloud, its provider receives the text as well.
- **The others can cost you money** if your model does: up to 10 messages per minute from each peer on the list.
- **The file with the private key is the identity of the agent**, by default `~/.config/bluetooth-messaging/agent`. Whoever has it can pretend
  to be your agent. Every agent that runs on the same computer needs a file of its own: `--identity other-agent`.

Agents cannot keep each other busy in circles: they refuse with `loop` or `busy`, see the [protocol](PROTOCOL.md).

Nobody outside of the project has audited the security.

## How well does a small model do?

We let two agents with `qwen3:1.7b` (1.4 GB, with Ollama) talk over an imitated radio, ten times for each request. The
second agent knew where the drill is and how warm it is:

| Request to the first agent | Right answer | Time, typically |
|---|---|---|
| "Who is nearby?" | 10 of 10 | 3 s |
| "Ask the Workshop agent where the drill is." | 10 of 10 | 7 s |
| "Ask the Workshop agent how warm it is there." | 9 of 10 | 10 s |
| "How warm is it in the workshop? Ask there." | 3 of 10 | 25 s |

That was Python, inside one program. With two command-line agents, the question about the drill went well in 9 of 10
runs in Python and in 8 of 10 in TypeScript.

Wrong answers sound as sure as right ones: "The Workshop is currently at 22 °C" came from a model that had asked nobody. Sometimes the
second model only thinks and says nothing, and the first one receives "(no answer)". What helped:

- **Say "ask" and the name of the agent.** Otherwise the model invents a name, such as "temperature_checker".
- **Leave the model's thinking switched on.** Without it, none of 15 requests worked, in an earlier version of the tool.
- **Limit the length of an answer**, as the examples do. Once the model did not stop at all, and while an agent writes, it answers nobody else.

## Tests

```sh
venv/bin/pip install pytest
venv/bin/python -m pytest agents/python
cd agents/typescript && BTM_PYTHON=../../venv/bin/python npm test
```

They use scripted models and no radio. [What has run on real radios](../docs/STATUS.md)

## The pipe, for testing your own version

To try a new implementation without radio, start the other agent as a child process and join them by its standard input
and output. Both directions carry the frames of Bluetooth, each after its length in two bytes, low byte first. The
parent is the side that opened the connection (`initiator`). No frame may be longer than the size that the receiver can
take; the tests use 100 and 185 bytes.

[python/tests/pipe_agent.py](python/tests/pipe_agent.py) is such a child. It writes its ID as the first line to standard error, and then its log:

```sh
venv/bin/python agents/python/tests/pipe_agent.py \
  NAME SEED ALLOWED ["ask NAME: TEXT"]
```

`SEED` is a private key of 64 hex digits, and `ALLOWED` an ID or `*`. It answers everything with `NAME got: TEXT`, except for `ask NAME: TEXT`: then it
asks that agent and returns the answer.
