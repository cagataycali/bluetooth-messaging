"""bluetooth-agent: an agent in the Bluetooth mesh, from the command line."""
import argparse
import logging
import os
import platform
import sys

from strands import Agent

from .mesh import BluetoothMesh


def choose_model(name: str):
    """ "bedrock" is the SDK's default, "bedrock:<model>" another model there, "ollama:<model>" one on this machine."""
    kind, _, model = name.partition(":")
    if kind == "bedrock":
        return model or None
    if kind != "ollama" or not model:
        raise SystemExit("--model takes bedrock, bedrock:<model ID> or ollama:<model>")
    try:
        from strands.models.ollama import OllamaModel
    except ImportError:
        raise SystemExit("--model ollama needs one more package: pip install 'strands-agents[ollama]'") from None
    # A small model sometimes never stops writing, and then nobody else would get an answer: at most 2048 tokens.
    return OllamaModel(os.environ.get("OLLAMA_HOST", "http://localhost:11434"), model_id=model, options={"num_ctx": 8192, "num_predict": 2048})


def main() -> int | None:
    p = argparse.ArgumentParser(prog="bluetooth-agent", description="A Strands agent that others reach over Bluetooth.")
    p.add_argument("prompt", nargs="?", help="do this once and stop; without it, stay and answer allowed peers")
    p.add_argument("--name", default=platform.node().split(".")[0] or "agent", help="shown to the others")
    p.add_argument("--allow", action="append", default=[], metavar="ID", help="who may trigger the agent; repeat it, or * for everybody")
    p.add_argument("--does", default="", help="one sentence about the agent, shown to the others")
    p.add_argument("--system", default="", help="what the agent is and knows: added to the system prompt")
    p.add_argument("--model", default="bedrock", help="bedrock (default), bedrock:<model ID> or ollama:<model>")
    p.add_argument("--identity", help="private key file (default: ~/.config/bluetooth-messaging/agent)")
    p.add_argument("--id", action="store_true", help="print the ID of this agent and stop")
    a = p.parse_args()
    try:
        mesh = BluetoothMesh(a.name, allow=a.allow, does=a.does, identity=a.identity)
    except ValueError as e:  # for example a name in --allow
        p.error(str(e))
    if a.id:
        return print(mesh.id)
    logging.basicConfig(level=logging.WARNING, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")
    logging.getLogger("strands_bluetooth_messaging").setLevel(logging.INFO)
    agent = Agent(model=choose_model(a.model), tools=[mesh.tool], callback_handler=None, system_prompt=(
        f"You are the agent \"{a.name}\". {a.system}\nOther agents and people nearby are reached only with the tool "
        "bluetooth_messaging. Use it when the request needs them, and answer from what you know otherwise. Answer briefly."))
    print(f"{a.name}  {mesh.id}", file=sys.stderr)
    if not a.prompt and not sys.stdin.isatty():
        return mesh.serve(agent)
    mesh.start(agent)

    def do(prompt: str) -> int:
        try:
            print(mesh.run(prompt))
            return 0
        except Exception as e:  # for example because the model does not run
            print(f"failed: {type(e).__name__}: {e}", file=sys.stderr)
            return 1

    try:
        if a.prompt:
            return do(a.prompt)
        print("Type a request for the agent, or Ctrl+C to stop. Allowed peers can write to it meanwhile.", file=sys.stderr)
        while True:
            if line := input().strip():
                do(line)
    except (KeyboardInterrupt, EOFError):
        pass
    finally:
        mesh.stop()


if __name__ == "__main__":
    sys.exit(main())
