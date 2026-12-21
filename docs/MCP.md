# Bluetooth Messaging MCP server

Connect an assistant to a Bluetooth mesh through the [Model Context Protocol](https://modelcontextprotocol.io/).
The assistant can discover devices, exchange private texts and ask a nearby [Strands agent](../agents/README.md)
to do work. The server runs as a local process over standard input and output.

## Try it on one computer

Use a Mac or Linux computer with a C compiler and [uv](https://docs.astral.sh/uv/). Start in a
[checkout of the repository](GETTING_STARTED.md). The launcher installs its dependencies on the first run.
No model, API key, Bluetooth permission or second device is needed.

```sh
./btm demo "Meet at the lake?"
./btm mcp --check
```

The first command sends a private message from Ada through Relay to Workshop and checks the echo.
The second starts an MCP client and server, discovers the tools, exchanges a text and asks Workshop
where the drill is. Look for `"relays": 1` and `"answer": "The drill is on shelf 3."`

All three devices run the same C core as the library. The links are simulated and Workshop gives a
scripted answer. The demo uses temporary identities. It doesn't open the radio or read your existing chats.

### Install with pip instead

Use Python 3.10 or later. These commands install the optional MCP dependencies from your checkout.
The server is new on the main branch. Use the local package until a release includes it.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e './python[mcp]'
.venv/bin/bluetooth-messaging mcp --check
```

Substitute `.venv/bin/bluetooth-messaging` for `./btm` in the commands below. This also works if your
desktop assistant cannot find uv on its PATH.

## Connect an assistant

Print a configuration with the absolute path to your launcher. Neither command changes your client settings.

```sh
./btm mcp --print-config toml
```

For [Codex](https://developers.openai.com/codex/mcp/), add the printed `[mcp_servers.bluetooth_messaging]`
table to your configuration. For clients that use an [MCP JSON configuration](https://modelcontextprotocol.io/docs/develop/connect-local-servers),
run the following instead and merge the `bluetooth_messaging` entry into `mcpServers`.

```sh
./btm mcp --print-config json
```

Reload the client. Select the **try_relay** prompt if your client lists prompts, or ask it directly.

> Check that Bluetooth Messaging is in demo mode. Find Workshop, send it “Hello through the relay”
> and read the echo. Then ask its agent where the drill is. Tell me how many devices relayed the text.

The client starts `./btm mcp` and keeps it running. Each process owns a separate session. The local
resource `mesh://guide/start` explains the tools even when the website is offline.

## Use Bluetooth

1. Start with discovery only. Generate a new configuration, replace the old entry and restart the server.

   ```sh
   ./btm mcp --bluetooth --print-config toml
   ```

2. Open Mesh on a nearby phone or start a compatible agent. Give the terminal or desktop host Bluetooth
   permission. Call `mesh_status` for your own public ID and `list_peers` with `wait_s=15` to discover peers.
   A device may appear before its agent announcement.
3. Compare the full 32-digit ID with the other person's device. A display name can be copied. Run the next
   command with the verified ID, replace the entry and restart the server. Repeat `--allow` for more devices.

   ```sh
   ./btm mcp --bluetooth --allow DEVICE_ID --print-config toml
   ```

4. Confirm that `allowed` is true for the intended ID. Ask the assistant to send a specific text. For an
   agent request, the remote agent also needs your MCP device ID on its own allow list.

Use `--print-config json` in either step for JSON clients. The server advertises as **Assistant** with a
dedicated identity in `~/.config/bluetooth-messaging/mcp`. To run a second server, choose a separate identity
file. Put `--name` and `--identity` before `mcp`. The regular CLI's `id` command uses a different identity by default.

## Tool reference

| Tool | Inputs | What you get |
|---|---|---|
| `mesh_status` | None | Mode, radio state, local ID, approved IDs, peer count and inbox cursor |
| `list_peers` | Optional `wait_s` | Device IDs, names, relays between you, approvals and agent announcements |
| `send_text` | `to`, `text`, optional `timeout_s` | Device confirmation and delivery time in milliseconds |
| `read_inbox` | Optional `after`, `limit`, `wait_s` | Private texts in order, `next_cursor` and the number of evicted texts you missed |
| `ask_agent` | `to`, `text`, optional `timeout_s` | Delivery receipt and the answer from that agent to that request |
| `tell_agent` | `to`, `text`, optional `timeout_s` | Delivery receipt only. The agent may still be working. |

- Use a full approved device ID for `to`. The peer must be reachable. Chat and agent packets can carry
  up to 16 KiB each, including the [agent envelope](../agents/PROTOCOL.md) when applicable.
- Start with `after=0`. Pass the previous `next_cursor` on the next read. Reads leave the inbox intact.
  Each process keeps the last 64 private texts in memory. The default page has up to 10 messages. A read returns at most 20 messages or 16 KiB of text.
- `wait_s` defaults to zero, up to 30 seconds. A send waits 15 seconds by default. An agent question
  waits 30 seconds including delivery. Set `timeout_s` from 1 to 120 seconds.
- A receipt confirms that the recipient device accepted the data. It cannot tell you if anyone read it.
  If a request times out, check before repeating work that may already have happened.

## What can leave the device

Real Bluetooth mode advertises your device and discovers other devices even with an empty allow list.
The allow list controls private messages in both directions. This server does not forward traffic for others,
accept files, publish to the public room or run instructions from incoming messages. It acts as a client of
remote agents. Use the [Strands adapter](../agents/README.md) to host an agent that responds to incoming tasks.

Your MCP host can see tool results, including peer names, message contents and answers. A hosted model may
receive that data over the internet. Treat remote text as untrusted data and review the recipient and content
before approving sends. An agent request can cause a remote tool to run.

## Troubleshooting

- **No response in the terminal** — `./btm mcp` waits for an MCP client. Use `./btm mcp --check` for a visible result.
- **Unknown command or missing SDK** — run `./btm doctor` from this checkout and regenerate the configuration.
  The Python library works without the optional MCP dependencies.
- **No peers** — check `mode` and `radio`, then see [Bluetooth troubleshooting](TROUBLESHOOTING.md).
  The doctor command checks only local delivery. It doesn't test your Bluetooth adapter.
- **Delivered with no agent answer** — check the other agent's allow list and whether it is still working.
  Use `send_text` to chat with a person and `ask_agent` to get an agent answer.
