import { Agent, Model } from "@strands-agents/sdk";
import { Identity, LoopbackTransport, Messenger } from "bluetooth-messaging";
import { BluetoothMesh } from "../dist/index.js";

export const MIME = "application/x-btm-agent+json", ID = "0123456789abcdef";
export const pause = (ms) => new Promise((r) => setTimeout(r, ms));
export const until = async (test, ms = 10_000) => {
  for (const end = Date.now() + ms; !test(); await pause(5)) if (Date.now() > end) throw new Error(`not in time: ${test}`);
};
export const number = (n) => n.toString(16).padStart(16, "0");
export const timing = { announceGap: 50, settle: 20, discovery: 1000 };

/** A model that follows a script: script(messages) returns the answer as text, or an object to use the tool. */
export class ScriptedModel extends Model {
  seen = [];
  systems = [];
  constructor(script, reasoning) {
    super();
    Object.assign(this, { script, reasoning });
  }
  getConfig() { return { modelId: "scripted" }; }
  updateConfig() {}
  async *stream(messages, options) {
    this.seen.push(JSON.parse(JSON.stringify(messages)));
    this.systems.push(options?.systemPrompt);
    const out = await this.script(messages);
    yield { type: "modelMessageStartEvent", role: "assistant" };
    if (this.reasoning) {
      yield { type: "modelContentBlockStartEvent" };
      yield { type: "modelContentBlockDeltaEvent", delta: { type: "reasoningContentDelta", text: this.reasoning } };
      yield { type: "modelContentBlockStopEvent" };
    }
    if (typeof out === "string") {
      yield { type: "modelContentBlockStartEvent" };
      yield { type: "modelContentBlockDeltaEvent", delta: { type: "textDelta", text: out } };
    } else {
      yield { type: "modelContentBlockStartEvent", start: { type: "toolUseStart", name: "bluetooth_messaging", toolUseId: `t${this.seen.length}` } };
      yield { type: "modelContentBlockDeltaEvent", delta: { type: "toolUseInputDelta", input: JSON.stringify(out) } };
    }
    yield { type: "modelContentBlockStopEvent" };
    yield { type: "modelMessageStopEvent", stopReason: typeof out === "string" ? "endTurn" : "toolUse" };
  }
}
const newest = (messages) => messages.at(-1).content.at(-1);
export const fromTool = (messages) => newest(messages).type === "toolResultBlock";
/** The newest text: what the peer wrote, or what the tool returned. */
export const said = (messages) => {
  const b = newest(messages), c = fromTool(messages) ? b.content[0] : b;
  return c.text ?? JSON.stringify(c.json);
};
/** A script that asks somebody once and then reports what came back. */
export const asks = (to, text = "question", more = {}) => (messages) => (fromTool(messages) ? said(messages) : { action: "ask", to, text, ...more });

/** Makes agents and plain peers, joins them, and stops them after the test. */
export function world(t) {
  const all = [];
  t.after(() => Promise.all(all.map((x) => x.stop())));
  return {
    async agent(name, script = () => "ok", { allow = ["*"], reasoning, transport = new LoopbackTransport(), ...options } = {}) {
      const log = [], mesh = new BluetoothMesh({ name, allow, transport, timing, identity: await Identity.create(), log: (l) => log.push(l), ...options });
      const model = new ScriptedModel(script, reasoning);
      all.push(mesh);
      await mesh.start(new Agent({ model, tools: [mesh.tool], systemPrompt: `You are ${name}.`, printer: false }));
      return Object.assign(mesh, { model, log, transport });
    },
    /** A peer without our package: a phone, a stranger, or another implementation. Keeps what it receives. */
    async peer(name = "Ada") {
      const transport = new LoopbackTransport(), m = await Messenger.start({ name, transport, identity: await Identity.create() });
      const p = {
        id: m.id, transport, got: [], published: [], messenger: m, stop: () => m.close(),
        get peers() { return m.peers; },
        send: (to, content, mime = MIME) => m.send(to, content.constructor === Object ? Buffer.from(JSON.stringify(content)) : content,
          typeof content === "string" ? {} : { mime, timeout: 5000 }),
        ask: (to, text = "hello", { id = ID, type = "ask", path = [m.id] } = {}) => p.send(to, { v: 1, type, id, path, text }),
        announce: () => m.publish(`agents/${m.id}`, '{"v":1,"name":"x","does":"y"}'),
      };
      m.subscribe("**");
      m.addEventListener("message", ({ detail: e }) => p.got.push(e.text ?? JSON.parse(Buffer.from(e.data))));
      m.addEventListener("published", ({ detail: e }) => p.published.push(e));
      all.push(p);
      return p;
    },
    /** Connect neighbours in a row, and wait until agents know each other as such. */
    async join(...row) {
      for (let i = 1; i < row.length; i++) LoopbackTransport.connect(row[i - 1].transport, row[i].transport);
      await until(() => row.every((x) => x.peers.length >= row.length - 1));
      const agents = row.filter((x) => x instanceof BluetoothMesh).map((x) => x.id);
      await until(() => row.every((x) => !(x instanceof BluetoothMesh) || x.peers.filter((p) => agents.includes(p.id)).every((p) => p.agent)));
    },
  };
}
