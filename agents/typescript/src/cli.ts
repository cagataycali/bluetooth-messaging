#!/usr/bin/env node
/** bluetooth-agent: an agent in the Bluetooth mesh, from the command line. */
import { hostname } from "node:os";
import { createInterface } from "node:readline/promises";
import { parseArgs } from "node:util";
import { Agent, BedrockModel, type Model } from "@strands-agents/sdk";
import { BluetoothMesh, loadIdentity } from "./mesh.js";

const HELP = `bluetooth-agent [options] [prompt]   With a prompt: do this once and stop. Without: answer allowed peers.
  --name NAME       shown to the others
  --allow ID        who may trigger the agent; repeat it, or * for everybody
  --does TEXT       one sentence about the agent, shown to the others
  --system TEXT     what the agent is and knows: added to the system prompt
  --model MODEL     bedrock (default), bedrock:<model ID> or ollama:<model>
  --identity FILE   private key file (default: ~/.config/bluetooth-messaging/agent)
  --id              print the ID of this agent and stop`;

function stop(why: string): never {
  console.error(why);
  process.exit(1);
}
async function chooseModel(name: string): Promise<Model | undefined> {
  const [kind, ...rest] = name.split(":"), modelId = rest.join(":");
  if (kind === "bedrock") return modelId ? new BedrockModel({ modelId }) : undefined;
  if (kind !== "ollama" || !modelId) stop("--model takes bedrock, bedrock:<model ID> or ollama:<model>");
  // Ollama speaks the OpenAI protocol; the SDK for TypeScript has no provider of its own for it.
  const { OpenAIModel } = await import("@strands-agents/sdk/models/openai").catch(() => stop("--model ollama needs one more package: npm install openai"));
  const baseURL = `${process.env.OLLAMA_HOST ?? "http://localhost:11434"}/v1`;
  // A small model sometimes never stops writing, and then nobody else would get an answer: at most 2048 tokens. Ollama
  // ignores the SDK's own setting maxTokens, which is sent as max_completion_tokens.
  return new OpenAIModel({ api: "chat", modelId, params: { max_tokens: 2048 }, apiKey: "ollama", clientConfig: { baseURL } });
}

const { values: a, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    name: { type: "string", default: hostname().split(".")[0] || "agent" }, allow: { type: "string", multiple: true, default: [] },
    does: { type: "string", default: "" }, system: { type: "string", default: "" }, model: { type: "string", default: "bedrock" },
    identity: { type: "string" }, id: { type: "boolean" }, help: { type: "boolean", short: "h" },
  },
});
if (a.help) {
  console.log(HELP);
} else if (a.id) {
  console.log((await loadIdentity(a.identity)).id);
} else {
  let mesh: BluetoothMesh;
  try {
    mesh = new BluetoothMesh({ name: a.name, allow: a.allow, does: a.does, ...(a.identity ? { identity: a.identity } : {}) });
  } catch (e) { // for example a name in --allow
    stop((e as Error).message);
  }
  const model = await chooseModel(a.model);
  const agent = new Agent({
    ...(model ? { model } : {}), tools: [mesh.tool], printer: false,
    systemPrompt: `You are the agent "${a.name}". ${a.system}\nOther agents and people nearby are reached only with the tool ` +
      "bluetooth_messaging. Use it when the request needs them, and answer from what you know otherwise. Answer briefly.",
  });
  await mesh.start(agent);
  console.error(`${a.name}  ${mesh.id}`);
  const prompt = positionals.join(" ");
  const run = async (text: string): Promise<boolean> => {
    try {
      console.log(await mesh.run(text));
      return true;
    } catch (e) { // for example because the model does not run
      console.error(`failed: ${e}`);
      return false;
    }
  };
  if (prompt) {
    if (!(await run(prompt))) process.exitCode = 1;
    await mesh.stop();
  } else if (process.stdin.isTTY) {
    console.error("Type a request for the agent, or Ctrl+C to stop. Allowed peers can write to it meanwhile.");
    const lines = createInterface({ input: process.stdin });
    process.once("SIGINT", () => { lines.close(); void mesh.stop(); });
    for await (const line of lines) if (line.trim()) await run(line);
    await mesh.stop();
  } else {
    await mesh.serve(agent);
  }
}
