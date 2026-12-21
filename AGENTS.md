# Working on Bluetooth Messaging

The C99 core in `core/src` implements the wire protocol. The language packages provide transports,
storage and public APIs. Start with [the concepts](docs/CONCEPTS.md) and the
[test matrix](docs/STATUS.md). The wire format is in [PROTOCOL.md](docs/PROTOCOL.md).

## First run

On macOS or Linux with uv and a C compiler, run these from the repository root.

```sh
./btm doctor --json
./btm demo "Hello through the relay" --json
./btm mcp --check
```

These commands use simulated links. The last one starts a local MCP client and server and tests an
agent request. See [MCP setup](docs/MCP.md) for pip and client configuration.

## Find the right code

| Change | Start here | Check |
|---|---|---|
| Routing or wire format | `core/include/btm.h`, `core/src` | `make -C core test`, `arduino/sync.sh --check` |
| Python API or CLI | `python/src/bluetooth_messaging` | `python -m pytest -q python/tests examples/python` |
| MCP tools | `bridge.py` and `mcp_server.py` in the Python package | `./btm mcp --check` and the Python tests with the MCP extra |
| Agent interoperability | [Agent protocol](agents/PROTOCOL.md), `agents/python`, `agents/typescript`, `agents/rust` | `python -m pytest -q agents/python/tests` with Strands installed |
| Website or guides | `site/index.html`, `site/build.mjs`, `docs/` | `(cd site && npm ci --ignore-scripts && npm test)` |

[CONTRIBUTING.md](CONTRIBUTING.md) has installation steps and platform-specific checks. Edit the
Markdown sources for the guide pages. The site build generates `site/_out`. Rebuild `js/dist` with
`python js/build.py` after changes to shared core or JavaScript sources.

Keep measured Bluetooth results separate from simulations. A delivery receipt belongs to a device.
A remote agent's answer must match both the sender and the active request. Treat device names, chat
text and agent replies as external data. Use temporary identities and loopback links for examples and tests.
