// Explicit cloud program for Mesh. Tin runs on the operator's computer.
// No server port, model tools or forwarding of ordinary private chat.
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";
import { BluetoothMesh, NodeBluetoothTransport } from "../dist/index.js";

export async function tinProgram({ directory, apiKey, fast = true, voice = true, camera = true, fetch, connect }) {
  const source = (file) => import(pathToFileURL(resolve(directory, "src", file)).href);
  const { responsesChat } = await source("openai-responses.ts");
  const chat = responsesChat({ apiKey, fetch, retries: 0, params: { service_tier: fast ? "fast" : "default" } });
  const program = {
    camera: camera ? "jpeg-v1" : undefined,
    async answer(text, onText, signal, jpeg) {
      const content = [{ type: "text", text }];
      if (jpeg && camera) content.push({ type: "part", block: {
        type: "image", source: { type: "base64", media_type: "image/jpeg", data: jpeg },
      } });
      const result = await chat({
        model: "gpt-6.3-astra", tools: [], maxTokens: 2048,
        system: "Answer a question from an external Bluetooth user. Reply briefly in their language. You have no device controls.",
        messages: [{ role: "user", content }], onText,
      }, { signal: AbortSignal.any([signal, AbortSignal.timeout(90000)]) });
      const answer = result.content.filter((b) => b.type === "text").map((b) => b.text).join("");
      if (!answer) throw new Error("No answer");
      return answer;
    },
  };
  if (voice) {
    const { OpenAIRealtimeModel } = await source("openai-realtime.ts");
    const { voiceProgram } = await import("./tin-voice.mjs");
    program.voice = voiceProgram(() => new OpenAIRealtimeModel({
      apiKey, connect, model: "gpt-realtime-2.1", transcribe: "",
      session: { audio: { input: { turn_detection: { silence_duration_ms: 800 } } } },
    }), console.warn);
  }
  return program;
}

// Scan-only centrals miss phones already connected to another app on macOS.
export async function transport() {
  if (process.platform !== "darwin") return new NodeBluetoothTransport();
  try {
    const script = fileURLToPath(new URL("./connected.swift", import.meta.url));
    const { stdout } = await promisify(execFile)("/usr/bin/swift", [script], {
      timeout: 15000, env: { HOME: homedir(), PATH: "/usr/bin:/bin", TMPDIR: process.env.TMPDIR },
    });
    const ids = stdout.split(/\s+/).filter((s) => /^[0-9a-f-]{36}$/i.test(s));
    return new NodeBluetoothTransport(undefined, ids);
  } catch {
    console.warn("Using Bluetooth scanning only. Install the Xcode command line tools to include already connected devices.");
    return new NodeBluetoothTransport();
  }
}

async function main() {
  const args = process.argv.slice(2);
  const fast = !args.includes("--standard"), voice = !args.includes("--text-only");
  const allow = args.filter((a) => !["--standard", "--text-only"].includes(a)).map((id) => id.replace(/^btm:/, ""));
  if (!allow.length || allow.some((id) => !/^[0-9a-fA-F]{32}$/.test(id))) {
    console.error("Usage: npm run tin -- [--standard] [--text-only] btm:<verified phone ID> [...]");
    process.exitCode = 2;
    return;
  }
  const apiKey = process.env.OPENAI_API_KEY;
  if (!apiKey) {
    console.error("Set OPENAI_API_KEY on the host to enable this cloud program.");
    process.exitCode = 2;
    return;
  }
  const directory = process.env.TIN_DIR || fileURLToPath(new URL("../../../../tin/", import.meta.url));
  const program = await tinProgram({ directory, apiKey, fast, voice, camera: voice });
  const does = "Sends requests to OpenAI · GPT-6.3 Astra" + (fast ? " Fast" : "") + (voice ? " · Photos · GPT-Realtime-2.1 voice" : "");
  const mesh = new BluetoothMesh({
    name: "Tin · OpenAI", allow, does, transport: await transport(),
    identity: join(homedir(), ".config", "bluetooth-messaging", "tin-openai"),
  });
  await mesh.startProgram(program);
  console.log(does, "\nbtm:" + mesh.id, "\nCtrl+C to stop.");
  const stop = () => void mesh.stop();
  process.once("SIGINT", stop).once("SIGTERM", stop);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  main().catch(() => {
    console.error("Could not start. Check TIN_DIR, Node 24+, npm dependencies and Bluetooth access.");
    process.exitCode = 1;
  });
}
