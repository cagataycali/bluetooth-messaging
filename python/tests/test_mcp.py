"""Talk to an installed server via MCP stdio, including the launch configuration."""
import asyncio
import json
import os
import subprocess
import sys

import pytest

pytest.importorskip("mcp")
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


def test_client_config_and_tools(tmp_path):
    env = os.environ.copy()
    env.pop("BTM_LAUNCHER", None)
    cmd = [sys.executable, "-m", "bluetooth_messaging", "mcp"]
    config = subprocess.check_output(cmd + ["--print-config", "json"], text=True, env=env)
    params = json.loads(config)["mcpServers"]["bluetooth_messaging"]
    assert params == {"command": sys.executable, "args": cmd[1:]}
    if sys.version_info >= (3, 11):
        import tomllib
        cfg = subprocess.check_output(cmd + ["--print-config", "toml"], text=True, env=env)
        assert tomllib.loads(cfg)["mcp_servers"]["bluetooth_messaging"] == params

    async def run():
        server = StdioServerParameters(**params, cwd=tmp_path, env={"HOME": str(tmp_path)})
        async with stdio_client(server) as streams, ClientSession(*streams) as client:
            await client.initialize()
            tools = {t.name: t for t in (await client.list_tools()).tools}
            assert set(tools) == {"mesh_status", "list_peers", "send_text", "read_inbox", "ask_agent", "tell_agent"}
            for name, tool in tools.items():
                assert tool.annotations.readOnlyHint == (name in {"mesh_status", "list_peers", "read_inbox"})
                assert tool.outputSchema
            guide, = (await client.list_resources()).resources
            assert "list_peers" in (await client.read_resource(guide.uri)).contents[0].text
            assert "Workshop" in (await client.get_prompt("try_relay")).messages[0].content.text

            async def call(name, **args):
                result = await client.call_tool(name, args)
                assert not result.isError, result.content
                return result.structuredContent

            status = await call("mesh_status")
            assert status["mode"] == "demo" and status["radio"] == "unused"
            relay, agent = (await call("list_peers"))["peers"]
            assert not relay["allowed"] and agent["agent"] and agent["relays"] == 1
            target = agent["id"]
            for to in ("Workshop", relay["id"], "0" * 32):
                assert (await client.call_tool("send_text", {"to": to, "text": "no"})).isError
            assert (await client.call_tool("read_inbox", {"wait_s": 31})).isError
            assert (await client.call_tool("read_inbox", {"limit": -1})).isError
            waiting = asyncio.create_task(call("read_inbox", wait_s=3))
            receipt = await call("send_text", to=target, text="Hello 🚲")
            assert receipt["delivered"] and receipt["recipient_id"] == target
            inbox = await waiting
            assert inbox["messages"] == [{"cursor": 1, "sender_id": target, "text": "Hello 🚲"}]
            results = await asyncio.gather(*(call("ask_agent", to=target, text=q) for q in ("Where is the drill?", "Hello")))
            assert "shelf 3" in results[0]["answer"] and "Try asking" in results[1]["answer"]
            assert (await call("tell_agent", to=target, text="Thanks"))["delivered"]
            assert not (await call("read_inbox", after=inbox["next_cursor"]))["messages"]
    asyncio.run(asyncio.wait_for(run(), 25))
    assert not (tmp_path / ".config/bluetooth-messaging").exists()


def test_gui_launch_config_preserves_only_the_required_uv_path(tmp_path):
    launcher = str(tmp_path / "sample project" / "btm")
    uv = str(tmp_path / "bin" / "uv")
    env = {**os.environ, "BTM_LAUNCHER": launcher, "BTM_UV": uv}
    args = ["--name", "My Assistant", "--identity", "mcp key", "mcp", "--bluetooth", "--allow", "AB" * 16]
    cmd = [sys.executable, "-m", "bluetooth_messaging", *args, "--print-config"]

    def generate(kind):
        return subprocess.check_output([*cmd, kind], text=True, cwd=tmp_path, env=env)

    config = json.loads(generate("json"))["mcpServers"]["bluetooth_messaging"]
    assert config["command"] == launcher
    assert config["env"] == {"BTM_UV": uv}
    assert config["args"] == ["--name", "My Assistant", "--identity", str(tmp_path.resolve() / "mcp key"),
                              "mcp", "--bluetooth", "--allow", "ab" * 16]
    if sys.version_info >= (3, 11):
        import tomllib
        assert tomllib.loads(generate("toml"))["mcp_servers"]["bluetooth_messaging"] == config
    assert not (tmp_path / "mcp key").exists()
