# Contributing to Bluetooth messaging

You can help by trying the [first chat](docs/FIRST_CHAT.md), fixing a confusing instruction or sending a small
change. The [test results](docs/STATUS.md) show which devices and connections still need a trial.

For a security or privacy problem, [contact the maintainer privately](docs/SECURITY.md#reporting-a-problem).
Keep names, device IDs, keys, locations, private messages and unedited logs out of public reports.

## Report a device test

Open a [device test report](https://github.com/cagataycali/bluetooth-messaging/issues/new?template=device_test.md).
Give each device a letter. Include its model, operating system, app or library version, and whether the screen was
on. Say how many devices took part, which pairs connected directly, and how you checked the route.

For example, A and C each connected to B. A could reach C only while B was running. A sent ten 100-byte texts to C
over one minute. C received ten, and A saw nine confirmations within five seconds. All three apps stayed open.

Report the number sent, received and confirmed separately. Include failures and the time you waited. For simulations,
give the command and settings so someone else can repeat the run. Keep simulated results separate from radio tests.

## Report a bug

Check [troubleshooting](docs/TROUBLESHOOTING.md) and search [existing issues](https://github.com/cagataycali/bluetooth-messaging/issues).
If the problem is new, [file a bug](https://github.com/cagataycali/bluetooth-messaging/issues/new?template=bug.md)
with the smallest example you can reproduce, what you expected and what happened.

## Run tests locally

Start in the [repository root](docs/GETTING_STARTED.md). Run the checks for the part you changed.
The following tests use simulated connections and need no Bluetooth hardware.

### Core and Arduino

Use Make and a C and C++ compiler with address and undefined behaviour sanitizers.

```sh
make -C core test
arduino/sync.sh --check
make -C arduino/test test
```

### Python and the protocol

Use Python 3.10 or newer on macOS or Linux and a C compiler. Reinstall the package after changing C or Python code.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install ./python pytest cryptography
.venv/bin/python -m pytest python/tests examples/python
.venv/bin/python examples/python/protocol_check.py
```

To work on the [MCP server](docs/MCP.md) or the Strands adapters, install both extras and verify the
client and server together. The agent tests use a scripted model.

```sh
.venv/bin/python -m pip install -e './python[mcp]' ./agents/python
.venv/bin/bluetooth-messaging mcp --check
.venv/bin/python -m pytest -q python/tests/test_bridge.py python/tests/test_mcp.py
.venv/bin/python -m pytest -q agents/python/tests
```

The [protocol check](examples/python/protocol_check.py) implements the [wire format](docs/PROTOCOL.md)
independently and exchanges messages with the library.

### JavaScript, Rust and the website

Use Node 22 for the website and a current stable Rust toolchain for the crate. Set `BTM_PYTHON` to the Python
executable from the previous step to include tests between languages. Chrome runs the optional browser tests.
Some React examples load dependencies from esm.sh.

```sh
export BTM_PYTHON="$PWD/.venv/bin/python"
node --test js/test/*.test.mjs
cargo test --locked --manifest-path rust/Cargo.toml --no-default-features
(cd site && npm ci --ignore-scripts && npm test)
```

To include the Rust Bluetooth backend, omit `--no-default-features`. See the [Rust guide](rust/README.md) for
platform dependencies. The site build uses Git tags to reproduce earlier releases.

For a crates.io release, use a clean checkout with Git symlinks enabled. From the repository root, run
`cargo publish --locked --manifest-path rust/Cargo.toml --registry crates-io --dry-run`. Cargo builds the
packaged sources in isolation. Remove `--dry-run` to upload the verified version.

### Swift and Kotlin

Run `swift test` on a Mac for the library. To test the app, generate the project with XcodeGen in
`apps/ios` and run the `MeshTests` target on an iPhone simulator.

For Kotlin, use Java 17, Android SDK platform 35, build tools 34.0.0 and a host C compiler.
The following runs the app and library tests against the host build of the C core.

```sh
(cd apps/android && ./gradlew -PskipNative -PdebugKey testDebugUnitTest :bluetooth-messaging:testDebugUnitTest)
```

For device builds, install NDK 28.2.13676358 and omit `-PskipNative`.

## Send a pull request

- Describe the change, how to reproduce the original problem and which checks you ran. Include a regression test
  for a fix where practical.
- Edit the shared protocol in [core](core). Run `arduino/sync.sh` to refresh the Arduino copy and include it in
  the change. Cargo follows the `rust/core` symlink to include the shared sources in the Rust package.
- If the bytes on the air change, update the [protocol](docs/PROTOCOL.md) and the independent check. Explain
  whether devices running the previous version can still communicate.
- Edit the web library in [js/src](js/src). The web tests use [js/dist](js/dist), including a compiled copy
  of the C core. To match CI, use Python 3.13. After changing either source, run `.venv/bin/python -m pip install ziglang==0.17.1` and
  `.venv/bin/python js/build.py` to [rebuild the files](js/build.py) before testing.
- Edit the Markdown documents and site sources directly. The site build writes to `site/_out`.
  Leave local build products, signing files and test data from real people out of the pull request.
