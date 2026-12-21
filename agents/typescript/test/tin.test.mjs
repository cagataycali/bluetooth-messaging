// The Bluetooth core, Opus, and (when TIN_DIR is set) Tin providers run locally.
// Only loopback radios and scripted provider responses are used.
import assert from "node:assert/strict";
import { test } from "node:test";
import { Identity, LoopbackTransport, encodeStreamPacket, decodeStreamPacket, load } from "bluetooth-messaging";
import Opus from "opusscript";
import { BluetoothMesh } from "../dist/index.js";
import { tinProgram } from "../examples/tin.mjs";
import { voiceProgram } from "../examples/tin-voice.mjs";
import { ID, pause, timing, until, world } from "./helpers.mjs";

await load();

async function station(t, program) {
  const w = world(t), phone = await w.peer("phone"), relay = await w.peer("relay");
  const transport = new LoopbackTransport(), log = [];
  const host = Object.assign(new BluetoothMesh({
    name: "Tin", identity: await Identity.create(), transport, timing,
    log: (line) => log.push(line), allow: [phone.id],
  }), { transport });
  t.after(() => host.stop());
  await host.startProgram(program);
  await w.join(phone, relay, host);
  return { phone, relay, host, log };
}

test("programs refuse empty and wildcard grants before starting the radio", async () => {
  for (const allow of [[], ["*"]]) {
    const mesh = new BluetoothMesh({ name: "Tin", allow, transport: new LoopbackTransport() });
    await assert.rejects(mesh.startProgram({}), /verified/);
  }
});

test("only explicit allowed asks stream, a private chat stays local and a duplicate costs no second request", async (t) => {
  let calls = 0;
  const { phone, relay, host, log } = await station(t, {
    async answer(text, onText) {
      calls++;
      onText("Hi ");
      onText("🌊".repeat(80));
      return "a private answer";
    },
  });
  const packets = [];
  phone.messenger.addEventListener("stream", ({ detail }) => packets.push(detail.packet));
  assert.equal(phone.peers.find((p) => p.id === host.id).hops, 1);
  await relay.ask(host.id, "stranger");
  await phone.send(host.id, "just chat");
  const ask = { v: 1, type: "ask", id: ID, path: [phone.id], text: "private question", stream: true, live: "text-v1" };
  await phone.send(host.id, ask);
  await phone.send(host.id, ask);
  await until(() => phone.got.some((m) => m.type === "answer") && packets.length === 2);
  assert.equal(calls, 1);
  assert.equal(relay.got.length, 0);
  assert.deepEqual(phone.got.find((m) => m.type === "answer"), {
    v: 1, type: "answer", id: ID, text: "a private answer", path: [host.id],
  });
  assert.ok(phone.got.some((m) => m.type === "progress" && m.seq === 1 && m.text === "Hi "));
  assert.equal(Buffer.from(packets[0].data).toString(), ID + ":0000:Hi ");
  assert.equal(packets[0].stream, parseInt(ID.slice(-4), 16));
  assert.equal(packets[1].seq, 1);
  assert.ok(packets[1].data.length <= 312);
  assert.equal(new TextDecoder("utf-8", { fatal: true }).decode(packets[1].data), ID + ":0023:" + "🌊".repeat(72));
  await phone.ask(host.id, "legacy", { id: "1123456789abcdef" });
  await until(() => phone.got.filter((m) => m.type === "answer").length === 2);
  assert.equal(packets.length, 2);
  assert.doesNotMatch(log.join(" "), /private question|private answer/);
});

function speech(t) {
  const opus = new Opus(16000, 1, Opus.Application.VOIP);
  t.after(() => opus.delete());
  const samples = Int16Array.from({ length: 320 }, (_, i) => Math.sin(i * 0.1) * 3000);
  const frame = opus.encode(Buffer.from(samples.buffer), 320);
  const data = Buffer.concat(Array(3).fill(Buffer.concat([Buffer.from([frame.length]), frame])));
  const voice = (seq, end = false) => encodeStreamPacket({ codec: "opus", stream: 512, seq, start: !seq, end, data: end ? undefined : data });
  return { opus, plain: voice(0), tagged: (seq, end) => Buffer.concat([Buffer.from("BTMV\x01"), voice(seq, end)]) };
}

test("private push-to-talk over a relay isolates callers, decodes 16 kHz and paces 24 kHz output", async (t) => {
  const { opus, plain, tagged } = speech(t);
  let opened = 0, stopped = 0;
  const inputs = [], heard = [], errors = [];
  const voice = voiceProgram(() => ({
    async start() { opened++; },
    async send(e) { inputs.push(e.audio); },
    async *receive() {
      yield { type: "audio_delta", audio: { samples: new Int16Array(517) } };
      yield { type: "audio_delta", audio: { samples: new Int16Array(2364) } };
      yield { type: "response_stop" };
    },
    async stop() { stopped++; },
  }), (message) => errors.push(message));
  const { phone, host, relay } = await station(t, { voice });
  await until(() => phone.published.some((e) => e.from === host.id));
  assert.equal(JSON.parse(Buffer.from(phone.published.find((e) => e.from === host.id).data)).voice, voice.protocol);
  phone.messenger.addEventListener("stream", ({ detail }) => heard.push(detail.packet));
  // Establish the private sessions. Neither ordinary text nor voice should call the provider.
  await phone.send(host.id, "hello");
  await relay.send(host.id, "hello");
  const send = (data) => phone.messenger.datagram(host.id, data);
  send(plain);
  send(tagged(2, true));
  send(tagged(0).slice(0, 15));
  relay.messenger.datagram(host.id, tagged(0));
  await pause(80);
  assert.equal(opened, 0);
  send(tagged(0));
  send(tagged(2));
  send(tagged(1));
  send(tagged(3, true));
  await until(() => heard.some((p) => p.end) && stopped === 1, 5000);
  send(tagged(0));
  await pause(80);
  assert.equal(opened, 1);
  assert.equal(inputs[0].rate, 24000);
  assert.deepEqual(inputs.map((p) => p.samples.length), [1440, 1440, 1440, 24000]);
  assert.ok(inputs[0].samples.some((s) => s));
  assert.deepEqual(heard.slice(0, 3).map((p) => [p.seq, p.start, p.end]), [[0, true, false], [1, false, false], [2, false, true]]);
  const data = heard[0].data;
  assert.equal(opus.decode(data.subarray(1, 1 + data[0])).length, 640);
  assert.deepEqual(errors, []);
});

test("Tin smooths a lost microphone packet and leaves the end-of-turn silence intact", async (t) => {
  const { tagged } = speech(t);
  const audio = [], errors = [];
  let stopped = false;
  const voice = voiceProgram(() => ({
    async start() {},
    async send(e) { audio.push(e.audio.samples); },
    async *receive() {
      yield { type: "audio_delta", audio: { samples: new Int16Array(480) } };
      yield { type: "response_stop" };
    },
    async stop() { stopped = true; },
  }), (message) => errors.push(message));
  t.after(() => voice.stop());
  // One missing 60 ms packet, then an out-of-order pair and a duplicate.
  for (const i of [0, 1, 4, 3, 3, 5]) voice.receive("phone", tagged(i, i === 5), () => {});
  await until(() => stopped, 4000);
  assert.deepEqual(errors, []);
  assert.deepEqual(audio.map(s => s.length), [1440, 1440, 1440, 1440, 1440, 24000]);
  assert.ok(audio[2].some(s => s !== 0), "the decoder should conceal the missing frame");
  assert.ok(audio[3].some(s => s !== 0), "speech should resume after the gap");
  assert.ok(audio.at(-1).every(s => s === 0));
});

const directory = process.env.TIN_DIR;
test("Tin sends the requested Astra tier and only visible fragments, with a scripted SSE response", { skip: !directory }, async () => {
  for (const fast of [true, false]) {
    const parts = [];
    let request;
    const program = await tinProgram({ directory, apiKey: "offline", fast, voice: false, fetch: async (_, opts) => {
      request = JSON.parse(opts.body);
      const events = [
        { type: "response.reasoning_summary_text.delta", delta: "private" },
        { type: "response.output_text.delta", delta: "Hel" },
        { type: "response.output_text.delta", delta: "lo" },
        { type: "response.completed", response: { id: "test", status: "completed", output: [
          { type: "message", role: "assistant", content: [{ type: "output_text", text: "Hello" }] },
        ] } },
      ];
      return new Response(events.map((e) => "data: " + JSON.stringify(e) + "\n\n").join(""), { headers: { "Content-Type": "text/event-stream" } });
    } });
    const answer = await program.answer("hi", (part) => parts.push(part), new AbortController().signal);
    assert.equal(request.model, "gpt-6.3-astra");
    assert.equal(request.service_tier, fast ? "fast" : "default");
    assert.equal(request.store, false);
    assert.equal(request.stream, true);
    assert.equal(answer, "Hello");
    assert.deepEqual(parts, ["Hel", "lo"]);
    assert.equal(program.voice, undefined);
  }
});

test("Tin Realtime opens one GPT-Realtime-2.1 socket per press, without transcription or tools", { skip: !directory }, async (t) => {
  const { tagged } = speech(t);
  const events = [], out = [];
  let url, closed = 0;
  const program = await tinProgram({ directory, apiKey: "offline", connect: async (address) => {
    url = address;
    const socket = new EventTarget();
    const emit = (e) => socket.dispatchEvent(new MessageEvent("message", { data: JSON.stringify(e) }));
    socket.send = (json) => {
      const e = JSON.parse(json);
      events.push(e);
      if (e.type === "input_audio_buffer.append" && Buffer.from(e.audio, "base64").length === 48000) {
        emit({ type: "response.created", response: { id: "voice" } });
        emit({ type: "response.output_audio.delta", response_id: "voice", delta: Buffer.alloc(2880).toString("base64") });
        emit({ type: "response.done", response: { id: "voice" } });
      }
    };
    socket.close = () => closed++;
    return socket;
  } });
  t.after(() => program.voice.stop());
  for (const packet of [tagged(0), tagged(1), tagged(2, true)])
    program.voice.receive("phone", packet, (p) => out.push(decodeStreamPacket(p)));
  await until(() => closed && out.some((p) => p.end), 5000);
  assert.equal(new URL(url).searchParams.get("model"), "gpt-realtime-2.1");
  const config = events[0].session;
  assert.equal(config.audio.input.format.rate, 24000);
  assert.equal(config.audio.input.transcription, undefined);
  assert.equal(config.tools, undefined);
  assert.equal(closed, 1);
});

test("stopping cancels a pending voice connection and a late socket gets no audio", async (t) => {
  const { tagged } = speech(t);
  let open, sent = 0, stopped = 0;
  const voice = voiceProgram(() => ({
    start: () => new Promise((resolve) => { open = resolve; }),
    async send() { sent++; },
    async stop() { stopped++; },
  }));
  voice.receive("phone", tagged(0), () => assert.fail("late reply"));
  voice.receive("phone", tagged(1, true), () => assert.fail("late reply"));
  await pause(200);
  voice.stop();
  await until(() => stopped > 0);
  open();
  await until(() => stopped > 1);
  assert.equal(sent, 0);
});

test("a busy program refuses a second request and never exposes a provider error", async (t) => {
  let reject;
  const { phone, host, log } = await station(t, {
    answer: () => new Promise((_, fail) => { reject = fail; }),
  });
  await phone.ask(host.id);
  await until(() => reject);
  await phone.ask(host.id, "second", { id: "1111111111111111" });
  await until(() => phone.got.length);
  assert.equal(phone.got[0].text, "busy");
  reject(new Error("internal diagnostic"));
  await until(() => phone.got.length === 2);
  assert.equal(phone.got[1].text, "failed");
  assert.doesNotMatch(log.join(" "), /internal diagnostic/);
});

// Simulate a phone with a camera. Only providers see the inline payload.
const jpeg = Buffer.concat([Buffer.from([255, 216, 255, 224]), Buffer.alloc(10234), Buffer.from([255, 217])]).toString("base64");
const header = (id, photo) => Buffer.concat([Buffer.from("BTMV\x02"), Buffer.from([Number(photo)]), Buffer.from(id)]);

test("a missing or foreign photo never opens a model, even on stop or replay", async (t) => {
  const { tagged } = speech(t);
  let opened = 0;
  const failed = [];
  const voice = voiceProgram(() => { opened++; throw new Error("unexpected connection"); });
  t.after(() => voice.stop());
  const send = (id, flag, n, end = false) => voice.receive("phone",
    Buffer.concat([header(id, flag), tagged(n, end).subarray(5)]),
    () => assert.fail("unexpected sound"),
    (key) => ({ fail: (reason) => failed.push([key, reason]) }));
  const other = "1111111111111111";
  send(ID, 2, 0); // No new flag implicitly gains permission to call the model.
  send(ID.toUpperCase(), 1, 0);
  send(ID, 1, 4);
  send(ID, 1, 1, true);
  send(ID, 1, 0);
  voice.photo("other", ID, jpeg);
  voice.photo("phone", other, jpeg);
  send(ID, 1, 1, true);
  send(other, 0, 0);
  assert.deepEqual(failed, [[other, "busy"]]);
  await pause(220);
  voice.stop();
  await until(() => failed.length === 2);
  voice.photo("phone", ID, jpeg);
  send(ID, 1, 0);
  assert.equal(opened, 0);
  assert.deepEqual(failed.at(-1), [ID, "photo"]);
});

test("a matching voice image can arrive during a text request and only assistant words reach the phone", async (t) => {
  const { tagged } = speech(t);
  const inputs = [];
  let resolve;
  const voice = voiceProgram(() => ({
    async start() {},
    async send(input) { inputs.push(input); },
    async *receive() {
      yield { type: "transcript_delta", role: "user", delta: "private words" };
      yield { type: "transcript_delta", role: "assistant", delta: "**Blue.**" };
      yield { type: "response_stop" };
    },
    async stop() {},
  }));
  const { phone, host } = await station(t, {
    camera: "jpeg-v1", voice, answer: () => new Promise((done) => { resolve = done; }),
  });
  await phone.ask(host.id, "text request", { id: "aaaaaaaaaaaaaaaa" });
  await until(() => resolve);
  const send = (n, end) => phone.messenger.datagram(host.id, Buffer.concat([header(ID, true), tagged(n, end).subarray(5)]));
  send(0); send(1); send(2, true);
  await phone.send(host.id, { v: 1, type: "voice-image", path: [phone.id], id: ID, text: "", jpeg });
  await until(() => phone.got.some((m) => m.id === ID && (m.type === "answer" || m.type === "error")));
  assert.equal(inputs[0]?.type, "image");
  assert.equal(inputs[0]?.data, jpeg);
  assert.equal(inputs[1]?.type, "audio");
  assert.ok(phone.got.some((m) => m.type === "answer" && m.text === "**Blue.**"));
  assert.doesNotMatch(JSON.stringify(phone.got), /private words/);
  resolve("Text answer");
  await until(() => phone.got.some((m) => m.id === "aaaaaaaaaaaaaaaa" && m.text === "Text answer"));
});

test("camera-disabled and failed voice sessions send only generic, correlated errors", async (t) => {
  const { tagged } = speech(t);
  let called = 0;
  const voice = voiceProgram(() => ({
    async start() { called++; throw new Error("private diagnostic"); },
    async stop() {},
  }));
  const { phone, host, log } = await station(t, {
    voice, async answer() { assert.fail("photo should have been rejected"); },
  });
  const photo = { v: 1, type: "ask", path: [phone.id], id: ID, text: "read this", jpeg };
  await phone.send(host.id, photo);
  await phone.send(host.id, photo);
  await until(() => phone.got.length > 0);
  assert.deepEqual(phone.got.map((m) => [m.id, m.type, m.text]), [[ID, "error", "photo"]]);
  const next = "2222222222222222";
  phone.messenger.datagram(host.id, Buffer.concat([header(next, false), tagged(0).subarray(5)]));
  await until(() => phone.got.some((m) => m.id === next));
  assert.equal(called, 1);
  assert.ok(phone.got.some((m) => m.id === next && m.type === "error" && m.text === "failed"));
  assert.doesNotMatch(JSON.stringify([log, phone.got]), /private diagnostic|\/9j/);
});

test("only a deliberate photo question reaches Tin, through the relay to the streamed Responses input", { skip: !directory }, async (t) => {
  const requests = [];
  const program = await tinProgram({ directory, apiKey: "offline", voice: false, fetch: async (_, opts) => {
    requests.push(JSON.parse(opts.body));
    const events = [
      { type: "response.output_text.delta", delta: "**Green**" },
      { type: "response.completed", response: { id: "photo", status: "completed", output: [
        { type: "message", role: "assistant", content: [{ type: "output_text", text: "**Green** light" }] },
      ] } },
    ];
    return new Response(events.map((e) => "data: " + JSON.stringify(e) + "\n\n").join(""), { headers: { "Content-Type": "text/event-stream" } });
  } });
  const { phone, relay, host, log } = await station(t, program);
  await until(() => phone.published.some((e) => e.from === host.id));
  const info = JSON.parse(Buffer.from(phone.published.find((e) => e.from === host.id).data));
  assert.equal(info.camera, "jpeg-v1");
  assert.equal(info.voice, undefined);
  const ask = { v: 1, id: ID, type: "ask", text: "Which light?", path: [phone.id], stream: true, live: "text-v1", jpeg };
  await relay.send(host.id, { ...ask, path: [relay.id] });
  await phone.send(host.id, { ...ask, id: "0000000000000001", jpeg: "file:///tmp/unsafe" });
  await phone.send(host.id, { ...ask, id: "0000000000000002", type: "tell" });
  await phone.send(host.id, { ...ask, id: "0000000000000003", jpeg: jpeg + "junk" });
  await phone.send(host.id, ask);
  await phone.send(host.id, ask);
  await until(() => phone.got.some((m) => m.type === "answer"));
  assert.equal(requests.length, 1);
  assert.deepEqual(requests[0].input.at(-1).content, [
    { type: "input_text", text: ask.text },
    { type: "input_image", image_url: "data:image/jpeg;base64," + jpeg },
  ]);
  assert.ok(phone.got.some((m) => m.type === "progress" && m.id === ID && m.text === "**Green**"));
  assert.ok(phone.got.some((m) => m.type === "answer" && m.id === ID && m.text === "**Green** light"));
  assert.equal(relay.got.length, 0);
  assert.doesNotMatch(log.join(" "), /Which light|Green|\/9j/);
});

test("captioned voice correlates the photo and audio in both arrival orders, even with the same Opus stream number", { skip: !directory }, async (t) => {
  const { tagged } = speech(t);
  const sessions = [], heard = [], text = [];
  const program = await tinProgram({ directory, apiKey: "offline", connect: async () => {
    const session = [];
    sessions.push(session);
    const socket = new EventTarget();
    const emit = (e) => socket.dispatchEvent(new MessageEvent("message", { data: JSON.stringify(e) }));
    socket.send = (json) => {
      const e = JSON.parse(json);
      session.push(e);
      if (e.type === "input_audio_buffer.append" && Buffer.from(e.audio, "base64").length === 48000) {
        emit({ type: "response.created", response: { id: "voice" } });
        emit({ type: "response.output_audio_transcript.delta", response_id: "voice", delta: "A **" });
        emit({ type: "response.output_audio.delta", response_id: "voice", delta: Buffer.alloc(2880).toString("base64") });
        emit({ type: "response.output_audio_transcript.delta", response_id: "voice", delta: "green** light." });
        emit({ type: "response.done", response: { id: "voice" } });
      }
    };
    socket.close = () => {};
    return socket;
  } });
  const { phone, host, relay, log } = await station(t, program);
  await until(() => phone.published.some((e) => e.from === host.id));
  const info = JSON.parse(Buffer.from(phone.published.find((e) => e.from === host.id).data));
  assert.equal(info.captions, "text-v1");
  phone.messenger.addEventListener("stream", ({ detail }) => text.push(Buffer.from(detail.packet.data).toString()));
  phone.messenger.addEventListener("datagram", ({ detail }) => heard.push(Buffer.from(detail.data)));
  await phone.send(host.id, "hello");
  for (const [index, id] of [ID, "123456789abcdef0", "abcdef0123456789"].entries()) {
    const camera = index < 2;
    const sendImage = () => phone.send(host.id, { v: 1, type: "voice-image", path: [phone.id], id, text: "", jpeg });
    const sendVoice = (n, end = false) => phone.messenger.datagram(host.id, Buffer.concat([header(id, camera), tagged(n, end).subarray(5)]));
    if (index === 0) await sendImage();
    await pause(50);
    assert.equal(sessions.length, index);
    sendVoice(0); sendVoice(1); sendVoice(2, true);
    if (index === 1) {
      await relay.send(host.id, { v: 1, type: "voice-image", path: [relay.id], id, text: "", jpeg });
      await pause(100);
      assert.equal(sessions.length, index);
      await sendImage();
    }
    await until(() => phone.got.some((m) => m.id === id && m.type === "answer"), 5000);
    sendVoice(0); // A repeated voice packet cannot start another turn.
    assert.ok(heard.some((d) => d.subarray(0, 22).equals(header(id, camera)) && decodeStreamPacket(d.subarray(22))?.end));
    assert.ok(text.some((part) => part === id + ":0000:A **"));
    assert.ok(phone.got.some((m) => m.type === "answer" && m.id === id && m.text === "A **green** light."));
    const session = sessions[index];
    if (camera) {
      assert.equal(session[1].item.content[0].image_url, "data:image/jpeg;base64," + jpeg);
      assert.equal(session[2].type, "input_audio_buffer.append");
    } else {
      assert.equal(session[1].type, "input_audio_buffer.append");
      assert.ok(!session.some((e) => e.item));
    }
  }
  assert.equal(sessions.length, 3);
  assert.equal(relay.got.length, 0);
  assert.doesNotMatch(log.join(" "), /green|\/9j/);
});
