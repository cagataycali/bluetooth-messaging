"""A model that follows a script: the SDK's interface for custom providers, without any real model."""
import json

from strands.models import Model


def call(**input):
    """What a script returns to use the tool."""
    return input


class ScriptedModel(Model):
    """script(messages) returns the answer as text, or call(...) to use the tool."""

    def __init__(self, script):
        self.script, self.system, self.seen = script, [], []

    def get_config(self): return {}
    def update_config(self, **config): ...
    async def structured_output(self, *a, **k): yield {}

    async def stream(self, messages, tool_specs=None, system_prompt=None, **kwargs):
        self.system.append(system_prompt)
        self.seen.append(json.loads(json.dumps(messages)))
        out = self.script(messages)
        yield {"messageStart": {"role": "assistant"}}
        if isinstance(out, str):
            yield {"contentBlockStart": {"start": {}}}
            yield {"contentBlockDelta": {"delta": {"text": out}}}
        else:
            yield {"contentBlockStart": {"start": {"toolUse": {"name": "bluetooth_messaging", "toolUseId": f"t{len(self.seen)}"}}}}
            yield {"contentBlockDelta": {"delta": {"toolUse": {"input": json.dumps(out)}}}}
        yield {"contentBlockStop": {}}
        yield {"messageStop": {"stopReason": "end_turn" if isinstance(out, str) else "tool_use"}}


def said(messages) -> str:
    """The newest text: what the peer wrote, or what the tool returned."""
    c = messages[-1]["content"][-1]
    return c["toolResult"]["content"][0]["text"] if "toolResult" in c else c["text"]


def from_tool(messages) -> bool:
    return "toolResult" in messages[-1]["content"][-1]
