// The WebAssembly build has to agree with the C core. The expected values come from a native build.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import { inspect } from "node:util";
import * as btm from "../dist/btm.mjs";

const hex = (b) => Buffer.from(b).toString("hex"), raw = (s) => new Uint8Array(Buffer.from(s, "hex"));

test("IDs equal those of the C core", async () => {
  for (const [seed, id] of [
    ["0000000000000000000000000000000000000000000000000000000000000000", "c8d2f67e7ea711b667835e273ce6243d"],
    ["ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", "83130aee6628c75dc63d3e080449c93c"],
    ["02101e2c3a48566472808e9caab8c6d4e2f0fe0c1a28364452606e7c8a98a6b4", "54b17ac7d504f942143f9d0c38c2e6ce"],
    ["03182d42576c8196abc0d5eaff14293e53687d92a7bcd1e6fb10253a4f64798e", "7db1fec35ef58c36bf52d6d5878c6173"],
  ]) assert.equal((await btm.Identity.fromSeed(raw(seed))).id, id);
});

test("an identity does not show its secret", async () => {
  const me = await btm.Identity.create();
  assert.notEqual(me.id, (await btm.Identity.create()).id);
  assert.equal((await btm.Identity.fromSeed(me.seed)).id, me.id);
  assert.ok(!inspect(me, { showHidden: true }).includes(String(me.seed[0]) + ", " + me.seed[1]));
  assert.equal(JSON.stringify(me), JSON.stringify({ id: me.id }));
  await assert.rejects(btm.Identity.fromSeed(new Uint8Array(31)), TypeError);
  await assert.rejects(btm.Identity.load(), /IndexedDB/);
});

test("positions and directions", () => {
  const p = { fix: { latitude: 52.5163, longitude: -13.3777, accuracy: 4.5, age: 7 }, signal: -61, stopped: false };
  assert.equal(hex(btm.encodePosition(p)), "0103f8594d1f98b906f82d000700c3");
  assert.deepEqual(btm.decodePosition(btm.encodePosition(p)), p);
  assert.deepEqual(btm.decodePosition(btm.encodePosition({ stopped: true })), { fix: null, signal: null, stopped: true });
  assert.equal(btm.decodePosition(new Uint8Array(15)), null);
  const { distance, bearing } = btm.direction({ latitude: 52.5163, longitude: 13.3777 }, { latitude: 48.8584, longitude: 2.2945 });
  assert.ok(Math.abs(distance - 879087.67460552882) < 1e-6 && Math.abs(bearing - 246.85572326193278) < 1e-9);
  assert.ok(Math.abs(btm.signalDistance(-70) - 2.7542287033381663) < 1e-12);
});

test("stream packets and the jitter buffer", () => {
  const packet = { codec: "text", stream: 0xbeef, seq: 513, data: "hi", start: true, more: true };
  assert.equal(hex(btm.encodeStreamPacket(packet)), "02030900efbe01026869");
  const back = btm.decodeStreamPacket(btm.encodeStreamPacket(packet));
  assert.deepEqual(back, { codec: "text", stream: 0xbeef, seq: 513, data: raw("6869"), start: true, end: false, key: false, more: true });
  assert.equal(btm.decodeStreamPacket(raw("01")), null);
  assert.throws(() => btm.encodeStreamPacket({ ...packet, data: new Uint8Array(313) }), { code: -3 });

  const j = new btm.JitterBuffer(3), push = (seq, more) =>
    j.push(btm.decodeStreamPacket(btm.encodeStreamPacket({ codec: "opus", stream: 1, seq, data: [String(seq)].join(), ...more })));
  const pop = () => { const p = j.pop(); return typeof p === "string" ? p : Buffer.from(p.data).toString(); };
  push(1); push(0);
  assert.equal(pop(), "wait");
  push(2); push(4, { end: true });
  assert.deepEqual([pop(), pop(), pop(), pop(), pop(), pop()], ["0", "1", "2", "lost", "4", "done"]);
  j.free();
  assert.equal(j.pop(), "done");
});

test("places", () => {
  const { parsePlace, formatPlace } = btm, example = "geo:41.00824,28.97836;u=8;label=Meeting%20point";
  const place = { latitude: 41.00824, longitude: 28.97836, accuracy: 8, label: "Meeting point" };
  assert.deepEqual(parsePlace(example), place);
  assert.equal(formatPlace(place), example);
  assert.equal(formatPlace({ latitude: -33.8567844, longitude: -0.00000001 }), "geo:-33.856784,0.00000");
  assert.deepEqual(parsePlace("geo:-90,180;new=1;flag;u=2.5"), { latitude: -90, longitude: 180, accuracy: 2.5, label: "" });
  const long = formatPlace({ ...place, label: "é".repeat(29) + "x\u{1f600}" }); // 59 bytes, then one of 4 bytes
  assert.equal(parsePlace(long).label, "é".repeat(29) + "x");
  for (const bad of ["geo:91.00000,0.00000", "geo:0.00000,-180.00001", "geo:41.00824", "Look: " + example, example + " here", example + "\n",
    "geo:1.00000,2.00000;u=near", "geo:1.00000,2.00000;label=%ff", "geo:1.00000,2.00000;label=" + "x".repeat(61), "geo:1.00000,2.00000;crs=moon", "", null])
    assert.equal(parsePlace(bad), null, String(bad));
  assert.throws(() => formatPlace({ latitude: 91, longitude: 0 }), RangeError);
  assert.throws(() => formatPlace({ latitude: NaN, longitude: 0 }), RangeError);
});

test("topics", () => {
  for (const [p, t, want] of [["a/*/c", "a/b/c", true], ["a/*", "a/b/c", false], ["a/**", "a/b/c", true], ["**", "x", true]])
    assert.equal(btm.topicMatches(p, t), want, `${p} ${t}`);
});

const classic = async () => new Function(await readFile(new URL("../dist/btm.js", import.meta.url), "utf8") + "return BluetoothMessaging;")();

test("the classic script offers the same names", async () => {
  const global = await classic();
  assert.deepEqual(Object.keys(global).sort(), Object.keys(btm).sort());
  await global.load(await readFile(new URL("../dist/btm.wasm", import.meta.url))); // the separate file works too
  assert.ok(global.topicMatches("a", "a"));
});

test("a closed messenger gives its memory back", async (t) => {
  const real = WebAssembly.instantiate;
  let memory;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const instance = await real(...args);
    memory = instance.exports.memory;
    return instance;
  });
  const { Messenger, Identity, LoopbackTransport, JitterBuffer } = await classic(); // a copy of its own
  const once = async () => {
    const m = await Messenger.start({ name: "x", transport: new LoopbackTransport(), identity: await Identity.create() });
    new JitterBuffer().free();
    await m.close();
  };
  await once();
  const size = memory.buffer.byteLength;
  for (let i = 0; i < 20; i++) await once();
  assert.equal(memory.buffer.byteLength, size);
});
