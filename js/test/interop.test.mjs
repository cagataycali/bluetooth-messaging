// The JavaScript Messenger talks to the Python one through pipes. Needs a Python that has the package installed:
//     BTM_PYTHON=/path/to/venv/bin/python npm test
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { once } from "node:events";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { Identity, Messenger } from "../dist/btm.mjs";
import { bytesOf, next, random, until } from "./helpers.mjs";

class PipeTransport {
  constructor(input, output) { Object.assign(this, { input, output }); }
  start(host) {
    this.host = host;
    this.link = host.linkUp({ initiator: true, mtu: 100 });
    let rest = Buffer.alloc(0);
    this.input.on("data", (d) => {
      rest = Buffer.concat([rest, d]);
      while (rest.length >= 2 && rest.length >= 2 + rest.readUInt16LE()) {
        const end = 2 + rest.readUInt16LE();
        host.received(this.link, new Uint8Array(rest.subarray(2, end)));
        rest = rest.subarray(end);
      }
    });
    host.bluetooth("on");
  }
  flush(link) {
    for (let f; (f = this.host.nextFrame(link)); ) this.output.write(Buffer.concat([Buffer.from([f.length & 255, f.length >> 8]), f]));
  }
  stop() { this.output.end(); }
}

const python = process.env.BTM_PYTHON;
test("text, file and channel with the Python library", { skip: !python && "BTM_PYTHON is not set" }, async (t) => {
  const seed = random(32), folder = await mkdtemp(join(tmpdir(), "btm-"));
  const other = spawn(python, [fileURLToPath(new URL("python_peer.py", import.meta.url)), Buffer.from(seed).toString("hex"), folder]);
  const me = await Messenger.create({ name: "JavaScript", identity: await Identity.create(), transport: new PipeTransport(other.stdout, other.stdin) });
  t.after(async () => {
    await me.close();
    other.kill();
    await once(other, "exit");
    if (!process.env.BTM_KEEP) await rm(folder, { recursive: true });
  });
  let log = "";
  other.stderr.on("data", (d) => (log += d));
  await me.start();
  await until(() => me.peers.length).catch(() => assert.fail(log));

  const { id } = await Identity.fromSeed(seed);
  assert.equal(log.trim(), id, "both libraries derive the same ID");
  assert.deepEqual([me.peers[0].id, me.peers[0].name], [id, "Python"]);

  let answer = next(me, "message");
  await me.send(id, "grüß dich 👋");
  assert.equal((await answer).text, "Python got 'grüß dich 👋'");

  const data = random(250_001);
  answer = next(me, "message");
  await me.send(id, new File([data], "there.bin"));
  assert.deepEqual(await bytesOf((await answer).blob), data.toReversed());
  assert.equal((await answer).name, "back.bin");

  const key = Uint8Array.from({ length: 32 }, (_, i) => i);
  me.join(key);
  me.subscribe("answer/*");
  let said = next(me, "published");
  assert.equal(me.publish("test/a", "one").passedTo, 1);
  assert.equal((await said).text, "one was open");
  assert.deepEqual([(await said).urgent, (await said).key], [false, key]);
  assert.ok(Math.abs((await said).time - Date.now()) < 5000);
  said = next(me, "published");
  me.publish("test/b", "two", { key });
  assert.deepEqual([(await said).text, (await said).encrypted], ["two was encrypted", true]);
  said = next(me, "published");
  me.publish("test/c", "help", { urgent: true });
  assert.deepEqual([(await said).text, (await said).urgent], ["help was open and urgent", true]);
});
