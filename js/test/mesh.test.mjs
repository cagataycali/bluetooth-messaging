import assert from "node:assert/strict";
import { test } from "node:test";
import { Identity, LoopbackTransport, Messenger, SimulatedTransport, WebBluetoothTransport, encodeStreamPacket } from "../dist/btm.mjs";
import { bytesOf, next, pause, random, row, until } from "./helpers.mjs";

test("text both ways between two nodes", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  const atB = next(b, "message"), atA = next(a, "message");
  await Promise.all([a.send(b.id, "héllo 👋"), b.send(a.id, "")]);
  assert.deepEqual({ ...(await atB), transfer: 0, data: 0 },
    { type: "message", from: a.id, transfer: 0, kind: "text", mime: "text/plain", name: "", size: 11, text: "héllo 👋", data: 0, blob: null });
  assert.equal((await atA).text, "");
  assert.equal(a.peer(b.id).secure, true);
});

test("post snapshots a Node Buffer before its caller reuses it", async (t) => {
  const [a] = await row(t, ["Ada"]), [b] = await row(t, ["Ben"]);
  const buffer = Buffer.from([0, 1, 2, 3, 4, 5]);
  const received = next(b, "message");
  const { delivered } = a.post(b.id, buffer.subarray(1, 5));
  buffer.fill(9);
  LoopbackTransport.connect(a.transport, b.transport);
  await delivered;
  assert.deepEqual((await received).data, new Uint8Array([1, 2, 3, 4]));
});

test("files through a relay", async (t) => {
  const [a, r, b] = await row(t, ["Ada", "Relay", "Ben"]);
  const photo = random(300_001);
  for (const [content, kind, type] of [
    [new File([photo], "x.jpg", { type: "image/jpeg" }), "image", "image/jpeg"],
    [new File([photo], "page.html", { type: "text/html" }), "file", "application/octet-stream"], // never a page in our origin
  ]) {
    const got = next(b, "message");
    await a.send(b.id, content);
    const m = await got;
    assert.deepEqual([m.kind, m.name, m.mime, m.blob.type, m.size], [kind, content.name, content.type, type, photo.length]);
    assert.deepEqual(await bytesOf(m.blob), photo);
  }
  const got = next(b, "message");
  await a.send(b.id, photo);
  assert.deepEqual((await got).data, photo);
  assert.equal(a.peer(b.id).hops, 1);
  assert.deepEqual(new Set(r.neighbors()), new Set([a.id, b.id]));
  await until(() => a.neighbors(r.id).length === 2);
  assert.ok(r.stats.forwarded > 100);
});

test("a 10 MB file is read in slices", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  const part = random(1_000_000), file = new File(Array(10).fill(part), "big.bin");
  let largest = 0, reads = 0;
  const slice = file.slice.bind(file);
  file.slice = (from, to) => (reads++, (largest = Math.max(largest, to - from)), slice(from, to));
  file.arrayBuffer = () => assert.fail("read as a whole");
  const got = next(b, "message");
  await a.send(b.id, file);
  const back = await bytesOf((await got).blob);
  assert.equal(back.length, 10_000_000);
  assert.deepEqual(back.slice(9_000_000), part);
  assert.ok(largest <= 65536 && reads >= 152, `${reads} reads of at most ${largest}`);
});

test("a slow file holds nothing up for good", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  const data = random(200_000), slow = new Blob([data]), slice = slow.slice.bind(slow);
  slow.slice = (...x) => {
    const s = slice(...x), read = s.arrayBuffer.bind(s);
    s.arrayBuffer = () => pause(100).then(read);
    return s;
  };
  const got = next(b, "message", (m) => m.blob), text = next(b, "message", (m) => m.text);
  await Promise.all([a.send(b.id, slow), a.send(b.id, "meanwhile")]);
  assert.deepEqual(await bytesOf((await got).blob), data);
  assert.equal((await text).text, "meanwhile");
});

test("a file that cannot be read fails, the rest goes on", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  const gone = new Blob([random(200_000)]);
  gone.slice = () => ({ arrayBuffer: () => Promise.reject(new Error("gone")) });
  const failed = next(a, "failed");
  await assert.rejects(a.send(b.id, gone), { name: "TransferFailed", reason: "unreadable" });
  assert.equal((await failed).outgoing, true);
  await a.send(b.id, "still here");
});

test("the recipient restarts in the middle of a file", async (t) => {
  const me = await Identity.create(), radio = { rate: 2_000_000 };
  const [a] = await row(t, ["Ada"]);
  const start = async () => {
    const b = await Messenger.start({ name: "Ben", identity: me, transport: new LoopbackTransport() });
    t.after(() => b.close());
    LoopbackTransport.connect(a.transport, b.transport, radio);
    return b;
  };
  const first = await start(), data = random(700_000), half = next(first, "receiving", (e) => e.bytes > 400_000);
  const sending = a.send(me.id, new Blob([data]));
  await half;
  await first.close();
  const got = next(await start(), "message"); // knows nothing: everything has to be read again from the beginning
  await sending;
  assert.deepEqual(await bytesOf((await got).blob), data);
});

test("lossy and slow radio with a relay", async (t) => {
  const [a, , b] = await row(t, ["Ada", "Relay", "Ben"], { link: { loss: 0.03, latency: 5, rate: 200_000 } });
  const data = random(40_000), got = next(b, "message", (m) => m.data?.length === data.length);
  await a.send(b.id, "first");
  await a.send(b.id, data);
  assert.deepEqual((await got).data, data);
  assert.ok(a.stats.retransmits > 0);
});

test("ask before large files, reject, cancel, time out", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"], { autoAcceptLimit: 1000 });
  const data = random(5000);
  let offer = next(b, "offer"), sending = a.send(b.id, data);
  const o = await offer;
  assert.deepEqual([o.accepted, o.size, o.from], [false, 5000, a.id]);
  const got = next(b, "message");
  b.accept(o);
  await sending;
  assert.deepEqual((await got).data, data);

  offer = next(b, "offer");
  sending = a.send(b.id, data);
  b.reject(await offer);
  await assert.rejects(sending, { reason: "rejected" });

  offer = next(b, "offer");
  const out = a.post(b.id, data), stopped = next(b, "failed");
  await offer;
  a.cancel(b.id, out.transfer);
  await assert.rejects(out.delivered, { reason: "cancelled" });
  assert.equal((await stopped).reason, "cancelled");

  await assert.rejects(a.send((await Identity.create()).id, "nobody", { timeout: 300 }), { reason: "timeout" });
  assert.throws(() => a.post("not an ID", "x"), TypeError);
  assert.throws(() => a.post(a.id, "to myself"), { code: -1 });
});

test("publish, subscribe and private channels", async (t) => {
  const [a, b, c] = await row(t, ["Ada", "Ben", "Cleo"]);
  await until(() => a.peers.length === 2 && c.peers.length === 2);
  const key = random(32), atC = [];
  b.join(key);
  for (const m of [b, c]) m.subscribe("lab/**");
  c.addEventListener("published", (e) => atC.push(e.detail));
  const secret = next(b, "published");
  a.publish("lab/secret", "x", { key });
  const { type, data, time, ...rest } = await secret;
  assert.deepEqual(rest, { from: a.id, name: "Ada", topic: "lab/secret", text: "x", encrypted: true, key, urgent: false });
  assert.ok(Math.abs(time - Date.now()) < 5000, `sent at ${time}`);
  assert.equal(a.publish("lab/open", "y", { urgent: true }).passedTo, 1);
  assert.equal(b.publish("lab/other", "z").passedTo, 2); // Ben is in the middle
  await until(() => atC.length === 2);
  assert.deepEqual(atC.map((e) => [e.topic, e.encrypted, e.key, e.urgent]).sort(), // Cleo has no key, but passes it on
    [["lab/open", false, null, true], ["lab/other", false, null, false]]);
  assert.throws(() => a.publish("lab/x", new Uint8Array(321)), { code: -3 });
  c.unsubscribe("lab/**");
  b.leave(key);
  assert.throws(() => b.leave(key), { code: -4 });
});

test("publishing says when nobody is in range and when too much is waiting", async (t) => {
  const [a] = await row(t, ["Ada"]);
  assert.equal(a.publish("chat/public", "Hello?").passedTo, 0);
  const [b] = await row(t, ["Ben"]), link = LoopbackTransport.connect(a.transport, b.transport, { rate: 5000 });
  await until(() => a.peer(b.id));
  assert.throws(() => { for (let i = 0; i < 200; i++) a.publish("chat/public", random(300)); }, { code: -2 });
  assert.ok(a.publish("chat/public", "Help!", { urgent: true }).passedTo <= 1); // there is always room for this one
  link.disconnect();
  assert.equal(a.publish("chat/public", "Hello?").passedTo, 0);
  assert.throws(() => a.datagram(b.id, "x"), { name: "MeshError" });
});

test("a publication goes to a neighbour who shows up a moment later, and the number grows", async (t) => {
  const [[a], [b], [c]] = [await row(t, ["Ada"]), await row(t, ["Ben"]), await row(t, ["Cleo"])], seen = [];
  for (const m of [b, c]) m.subscribe("chat/public");
  a.addEventListener("passedOn", ({ detail }) => seen.push(detail));
  for (const m of [b, c]) LoopbackTransport.connect(a.transport, m.transport, { latency: 50 });
  const got = [next(b, "published"), next(c, "published")];
  const { publication, passedTo } = a.publish("chat/public", "Hello?"); // connected, but nobody has said who they are
  assert.equal(passedTo, 0);
  assert.equal((await Promise.all(got)).every((e) => e.text === "Hello?"), true);
  await until(() => seen.length === 2);
  assert.deepEqual(seen.map((e) => [e.type, e.publication, e.passedTo]), [["passedOn", publication, 1], ["passedOn", publication, 2]]);
  assert.deepEqual(new Set(seen.map((e) => e.to)), new Set([b.id, c.id]));
  assert.notEqual(a.publish("chat/public", "Again").publication, publication);
});

for (const wide of [false, true]) {
  test(`a message without an answer, wide: ${wide}: does another neighbour learn whom it is for?`, async (t) => {
    const heard = {}, people = [];
    for (const name of ["Ada", "Ben", "Cleo"]) {
      const transport = new LoopbackTransport(), start = transport.start;
      transport.start = (host) => start.call(transport, { ...host, received: (link, frame) => (heard[name] ?? host.received)(link, frame) });
      people.push(await Messenger.start({ name, transport, wide, identity: await Identity.create() }));
    }
    t.after(() => Promise.all(people.map((m) => m.close())));
    const [a, b, c] = people;
    for (const m of [b, c]) LoopbackTransport.connect(a.transport, m.transport);
    await until(() => a.peers.length === 2);
    await a.send(b.id, "Hello"); // from now on they have a session
    const address = Buffer.from(b.id, "hex"), seen = [];
    heard.Ben = () => {}; // Ben no longer answers
    heard.Cleo = (link, frame) => seen.push(address.equals(frame.subarray(23, 39))); // the field "to" of a frame
    await assert.rejects(a.send(b.id, "Are you there?", { timeout: 4000 }), { reason: "timeout" });
    assert.equal(seen.includes(true), wide);
  });
}

test("a neighbour with another version of the protocol", async (t) => {
  const transport = new LoopbackTransport();
  const a = await Messenger.create({ name: "Ada", transport, identity: await Identity.create() });
  t.after(() => a.close());
  let host;
  const start = transport.start.bind(transport);
  transport.start = (h) => start((host = h));
  await a.start();
  const link = host.linkUp({ initiator: false, mtu: 185 });
  for (const version of [1, 3]) {
    const other = next(a, "otherVersion"), frame = random(160); // an announcement of that version in one frame
    frame.set([0xc0, (version << 4) | 1, 7]);
    const l = version === 1 ? link : host.linkUp({ initiator: false, mtu: 185 });
    host.received(l, frame);
    assert.deepEqual(await other, { type: "otherVersion", version, newer: version === 3 });
  }
  assert.equal(a.stats.links, 2); // they stay open and quiet
  assert.equal(a.publish("chat/public", "Hello?").passedTo, 0); // nobody who could read it
});

test("nobody is lost when the computer sleeps", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  await a.send(b.id, "one");
  const lost = [], real = Date.now;
  for (const m of [a, b]) m.addEventListener("peerDown", (e) => lost.push(e.detail));
  const night = 8 * 3600_000;
  t.mock.method(Date, "now", () => real() + night); // performance.now() stood still meanwhile, as on a Mac
  b.subscribe("**");
  await pause(1500);
  await a.send(b.id, "two");
  const got = next(b, "published");
  a.publish("chat/public", "Good morning");
  assert.ok(Math.abs((await got).time - Date.now()) < 5000);
  assert.deepEqual(lost, []);
});

test("of two connections to the same peer one is closed", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  LoopbackTransport.connect(a.transport, b.transport);
  assert.deepEqual([a.stats.links, b.stats.links], [2, 2]);
  await until(() => a.stats.links === 1 && b.stats.links === 1);
  await a.send(b.id, "still connected");
});

test("a connection that the transport cannot close is ignored until it is needed", async (t) => {
  const [[a], [b]] = [await row(t, ["Ada"]), await row(t, ["Ben"])], unwanted = [];
  a.transport.close = (link) => unwanted.push(link);
  const both = [0, 1].map(() => LoopbackTransport.connect(a.transport, b.transport));
  await until(() => unwanted.length);
  assert.equal(a.stats.links, 1);
  await a.send(b.id, "one");
  const real = performance.now.bind(performance);
  t.mock.method(performance, "now", () => real() + 11_000);
  both[1 - unwanted[0]].disconnect();
  assert.equal(a.stats.links, 0);
  await b.send(a.id, "two"); // comes over the other one
  await a.send(b.id, "three");
  assert.equal(a.stats.links, 1);
});

/** An imitation of the browser's private file system. */
function disk(t, { write = async () => {}, close = async () => {} } = {}) {
  const files = [];
  const folder = {
    entries: async function* () {},
    async removeEntry(name) { files.find((f) => f.name === name).removed = true; },
    async getFileHandle(name) {
      const file = { name, data: new Uint8Array(5_000_000), closed: false, removed: false };
      files.push(file);
      return {
        getFile: async () => (assert.ok(file.closed), new File([file.data], name)),
        createWritable: async () => ({
          async write({ position, data }) {
            await write(position);
            file.data.set(data, position);
          },
          async close() {
            await close();
            file.closed = true;
          },
          async abort() {},
        }),
      };
    },
  };
  const storage = { getDirectory: async () => ({ getDirectoryHandle: async () => folder }) };
  Object.defineProperty(navigator, "storage", { value: storage, configurable: true });
  t.after(() => delete navigator.storage);
  return files;
}

test("a file is on the disk before its sender hears that it arrived", async (t) => {
  let closed = 0;
  const files = disk(t, { close: async () => { await pause(300); closed = performance.now(); } });
  const [a, b] = await row(t, ["Ada", "Ben"], { link: { loss: 0.001 } }); // so parts arrive in any order
  const data = random(5_000_000), got = next(b, "message");
  await a.send(b.id, new Blob([data]));
  assert.ok(closed && closed <= performance.now());
  assert.deepEqual(await bytesOf((await got).blob), data);
  assert.deepEqual([files.length, files[0].closed, files[0].removed], [1, true, false]);
  assert.ok(files[0].data.some((x, i) => x && i > 4_000_000), "it was written to the disk");
});

for (const [when, options] of [
  ["while writing", { write: async (position) => { if (position > 1_000_000) throw new DOMException("The disk is full", "QuotaExceededError"); } }],
  ["at the very end", { close: async () => { throw new DOMException("The disk is full", "QuotaExceededError"); } }],
]) {
  test(`a full disk ${when}: the sender gets to know`, async (t) => {
    const files = disk(t, options), [a, b] = await row(t, ["Ada", "Ben"]), failed = next(b, "failed");
    b.addEventListener("message", (e) => { if (e.detail.size > 100) assert.fail("it cannot be complete"); });
    await assert.rejects(a.send(b.id, new Blob([random(5_000_000)])), { name: "TransferFailed" });
    const { from, transfer, ...rest } = await failed;
    assert.deepEqual(rest, { type: "failed", peer: a.id, outgoing: false, reason: "unreadable" });
    await a.send(b.id, "small things still work");
    await until(() => files[0].removed);
  });
}

test("datagrams, positions and live streams", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  await until(() => a.peer(b.id));
  assert.throws(() => a.datagram(b.id, "too early"), { code: -5 });
  await next(a, "secured");
  const position = next(b, "position"), packet = next(b, "stream"), datagram = next(b, "datagram");
  a.sendPosition(b.id, { fix: { latitude: 1.5, longitude: 2.5, accuracy: 10 } });
  a.datagram(b.id, encodeStreamPacket({ codec: "text", stream: 7, seq: 0, data: "typing", start: true }), { bulk: true });
  a.datagram(b.id, random(440).fill(9));
  assert.deepEqual((await position).position, { fix: { latitude: 1.5, longitude: 2.5, accuracy: 10, age: 0 }, signal: null, stopped: false });
  assert.deepEqual([(await packet).packet.codec, Buffer.from((await packet).packet.data).toString()], ["text", "typing"]);
  assert.equal((await datagram).data.length, 440);
  assert.throws(() => a.datagram(b.id, new Uint8Array(441)), { code: -3 });
});

test("for await ends with close", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  await until(() => a.peer(b.id));
  const seen = [], loop = (async () => {
    for await (const e of a) {
      seen.push(e.type);
      if (e.type === "message") a.close();
    }
  })();
  b.post(a.id, "bye"); // not waiting: Ada closes before she has confirmed it
  await loop;
  assert.equal(seen[0], "peerUp"); // the peer was there before the loop
  assert.throws(() => a.peers, /closed/);
  assert.deepEqual(await a.events().next(), { value: undefined, done: true });
});

test("stop, start again and rename", async (t) => {
  const [a, b] = await row(t, ["Ada", "Ben"]);
  await a.send(b.id, "one");
  await a.stop();
  assert.equal(a.stats.links, 0);
  await a.start();
  LoopbackTransport.connect(a.transport, b.transport);
  const renamed = next(b, "peerUpdated", (e) => e.peer.name === "Ada Lovelace");
  a.rename("Ada Lovelace");
  await a.send(b.id, "two");
  await renamed;
});

test("simulated people answer", async (t) => {
  const me = await Messenger.create({ name: "Me", transport: new SimulatedTransport(), identity: await Identity.create() });
  t.after(() => me.close());
  me.subscribe("**");
  const temperature = next(me, "published", (e) => e.topic === "sensors/kitchen/temperature");
  await me.start();
  await until(() => me.peers.length === 3);
  assert.deepEqual(me.peers.map((p) => [p.name, p.hops, p.sensor]).sort((a, b) => a[1] - b[1]), [["Ada", 0, false], ["Ben", 1, false], ["Kitchen sensor", 2, true]]);
  const answer = next(me, "message");
  await me.send(me.peers.find((p) => p.name === "Ben").id, "hello");
  assert.equal((await answer).text, "This is Ben. You wrote: hello");
  const room = next(me, "published", (e) => e.topic === "chat/public");
  me.publish("chat/public", "Hi all");
  assert.equal((await room).name, "Ben");
  assert.match((await temperature).text, /^\d+\.\d$/);
});

test("without Web Bluetooth there is an explanation", async (t) => {
  assert.equal(WebBluetoothTransport.support().supported, false);
  const m = await Messenger.start({ name: "x", identity: await Identity.create() });
  t.after(() => m.close());
  assert.equal(m.bluetooth, "unsupported");
  await assert.rejects(m.connect(), /can't use Bluetooth/);
});
