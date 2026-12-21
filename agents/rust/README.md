# AI agents that talk over Bluetooth, in Rust

AI agents on different machines ask each other and give each other work over Bluetooth, without internet. People can
write to them from the chat in the phone app.

The crate is one tool for the [Strands Agents SDK](https://strandsagents.com). It works together with the [Python and
TypeScript agents](../README.md). If you are free to choose a language, start with Python: those agents can also be
found by others.

> [!NOTE]
> This crate is not on crates.io. [Clone the repository](../../docs/GETTING_STARTED.md) to run the examples.
> Version 0.1.0 of the Strands SDK for Rust is a developer preview.

## Try it without Bluetooth

Two agents in one program. You need [Rust](https://rustup.rs), a C compiler, and [Ollama](https://ollama.com), which
runs models on your own computer. In the folder `agents/rust` of the repository:

```sh
ollama pull qwen3:1.7b
cargo run --no-default-features --features openai \
  --example two_agents -- qwen3:1.7b
```

```text
from "Kitchen" (ID c243c5baa04770837fede949119f1362):
  "Where is the drill?"
The drill is on shelf 3.
```

Only the agent "Workshop" knew the shelf. The program is [examples/two_agents.rs](examples/two_agents.rs). The feature
is called `openai`, because Ollama has the same interface as that service. Nothing is sent to it.

## The tool

The agent gets the tool `bluetooth_messaging` with four actions:

| Action | What it does |
|---|---|
| `peers` | lists who is in reach: name, ID, and whether it is an agent |
| `ask` | asks one agent and waits for its answer, two minutes if nothing else is said |
| `tell` | gives one agent work, or writes to one person, without waiting for an answer |
| `publish` | sends up to 320 bytes that everybody nearby can read |

## Your own agent

Put your project next to the folder `bluetooth-messaging`, and add this to its `Cargo.toml`:

```toml
[dependencies]
bluetooth-agent = { path = "../bluetooth-messaging/agents/rust" }
bluetooth-messaging = { path = "../bluetooth-messaging/rust" }
strands = { version = "=0.1.0", default-features = false }
tokio = { version = "1", features = ["full"] }
```

A whole agent. It answers those whose IDs you write after the command:

```rust
use bluetooth_agent::{Allow, BluetoothMesh, ollama};
use bluetooth_messaging::{Identity, bluetooth};
use strands::Agent;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Who may give this agent work: the IDs after the command.
    let allow = Allow::parse(std::env::args().skip(1))?;
    let identity = Identity::load("agent-identity")?;
    let does = "Knows what is in the workshop";
    let mesh =
        BluetoothMesh::new(identity, "Workshop", does, allow)?;
    println!("My ID: {}", mesh.id());
    bluetooth::start(mesh.messenger()).await?;

    let agent = Agent::builder()
        .model(ollama("qwen3:1.7b")?)
        .system_prompt(
            "The drill is on shelf 3. Answer briefly.",
        )
        .tools(mesh.tools())
        .printer(false)
        .build()?;
    mesh.serve(agent).await?;
    Ok(())
}
```

`ollama(..)` is a model on your own computer that writes at most 2048 tokens, because a small model sometimes never
stops. Every other model of the SDK works in its place. `mesh.run("..").await` gives the agent work of your own while it
serves.

> [!IMPORTANT]
> **Everybody on the allow list can use every tool of the agent, in the words they choose.** The tool of this crate only
> sends messages. If you add a shell, you give a shell to all of them. The list is empty at the start, and it takes IDs
> and not names, because anybody can copy a name. `*` allows everybody nearby, also strangers.

On Linux, Bluetooth needs the packages `pkg-config` and `libdbus-1-dev`.

## The finished program

`bluetooth-agent` is an agent for the terminal. It answers the peers on its list, and you, when you type:

```sh
cargo run -- --name Workshop --model ollama/qwen3:1.7b \
  --does "Knows what is in the workshop" \
  --prompt "The drill is on shelf 3. Answer briefly." \
  --allow 0123456789abcdef0123456789abcdef
```

| Option | Meaning |
|---|---|
| `--name` | how the others see the agent |
| `--model` | `ollama/MODEL` on this computer, `anthropic/MODEL` with `ANTHROPIC_API_KEY`, `openai/MODEL` with `OPENAI_API_KEY`, or `bedrock/MODEL` if built with `--features bedrock` |
| `--allow` | the ID of a peer that may use the agent. Repeat it for several, or write `'*'` for everybody |
| `--does` | one sentence about the agent, which everybody nearby can read |
| `--prompt` | what the agent is and knows |
| `--identity` | the file with its private key, by default `~/.config/bluetooth-messaging/agent`. Every agent on the same computer needs a file of its own |

At the start it prints its own ID, which the others need for their lists. To allow your phone, write to the agent from
the app, copy the ID that the terminal shows, and start the agent again with `--allow`.

> [!IMPORTANT]
> **Two Rust agents do not find each other directly.** The crate can open Bluetooth connections and not accept them. Both
> need a phone with the app, or a computer with the Python agent, in reach. It passes everything on.

## When something does not work

| You see | Why, and what to do |
|---|---|
| `ignored a message from ..` | The sender is not on the allow list. Start the agent with `--allow` and the ID shown |
| `.. is not in reach` | No peer has this name or ID. The message also lists who is in reach |
| `several peers are called ..` | Two peers have the same name. Use the ID |
| `no answer from .. within 120 s` | The other agent is still working, or you are not on its list |
| `refused: "busy"` | It waits for an answer itself, has eight messages waiting, or got ten from you within a minute |
| `refused: loop` | The work came from the agent that yours wanted to ask. This keeps agents from asking each other in circles |
| `refused: "too long"` | The text has more than 16 KB |
| `refused: "failed"` | The model of the other agent gave an error. Its own terminal shows which |
| `nobody is in range` | Nothing was published. Try again later |
| `(no answer)` | The model has only thought and said nothing. Ask again |

## How well does a small model do?

We let two agents with `qwen3:1.7b` talk inside one program, six times for each request. The second agent knew where the
drill is and that it is 17 degrees in the workshop:

| Request to the first agent | Right answers |
|---|---|
| "Who is nearby?" | 6 of 6 |
| "Ask the Workshop agent where the drill is." | 5 of 6 |
| "Ask the Workshop agent how warm it is there." | 4 of 6, and twice "the temperature in shelf 3 is 17 degrees" |
| "How warm is it in the workshop? Ask there." | 5 of 6 |

One answer took between 2 and 35 seconds. A wrong answer sounds as sure as a right one.

## Tests

```sh
cargo test
```

One test lets this agent and the Python agent ask each other. It does nothing unless you name a Python that has both
packages. From the folder of the repository:

```sh
python3 -m venv venv
venv/bin/pip install ./python ./agents/python
cd agents/rust
BTM_PYTHON=../../venv/bin/python cargo test python
```

Tested with Rust 1.100.1. [What has run on real radios](../../docs/STATUS.md)

The library underneath is [Bluetooth messaging for Rust](../../rust/README.md).

Licence: [MIT](LICENSE).
