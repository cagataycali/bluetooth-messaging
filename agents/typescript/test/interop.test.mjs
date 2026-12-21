// A TypeScript agent and a Python agent in one mesh, joined by a pipe. Needs a Python that has the package installed:
//     BTM_PYTHON=/path/to/venv/bin/python npm test
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { Identity } from "bluetooth-messaging";
import { asks, said, until, world } from "./helpers.mjs";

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
test("TypeScript and Python agents trigger each other", { skip: !python && "BTM_PYTHON is not set" }, async (t) => {
  const seed = randomBytes(32), me = await Identity.create();
  const other = spawn(python, [fileURLToPath(new URL("../../python/tests/pipe_agent.py", import.meta.url)), "Python", seed.toString("hex"), me.id,
    "ask TypeScript: how warm is it?"]);
  let log = "";
  other.stderr.on("data", (d) => (log += d));
  const a = await world(t).agent("TypeScript", (m) => (said(m).includes("> how warm is it?") ? "21 degrees" : "?"), { identity: me, does: "Tests", transport: new PipeTransport(other.stdout, other.stdin) });
  t.after(async () => {
    other.kill("SIGINT");
    if (other.exitCode === null) await once(other, "exit");
  });
  await until(() => a.peers[0]?.agent, 20_000).catch(() => assert.fail(log));
  const { id } = await Identity.fromSeed(new Uint8Array(seed));
  assert.equal(log.split("\n")[0], id, "both derive the same ID");
  assert.deepEqual([a.peers[0].name, a.peers[0].id], ["Python", id]);

  // Python starts by itself and asks TypeScript.
  await until(() => log.includes("result: "));
  assert.deepEqual(JSON.parse(/result: (.*)/.exec(log)[1]), { name: "TypeScript", id: a.id, answer: "21 degrees" });

  // TypeScript asks Python.
  a.model.script = asks("Python", "grüß dich 👋\nsecond line");
  assert.deepEqual(JSON.parse(await a.run("go")), { name: "Python", id, answer: "Python got: grüß dich 👋\nsecond line" });

  // Python asks back while it answers: the path comes back to us, so we refuse.
  a.model.script = asks("Python", "ask TypeScript: are you there?");
  assert.match(JSON.parse(await a.run("go")).answer, /refused: loop\. This work came from "TypeScript" \(ID [0-9a-f]{32}\)/);

  // A text that needs many packets.
  const long = "ä".repeat(7000);
  a.model.script = asks("Python", long);
  assert.equal(JSON.parse(await a.run("go")).answer, `Python got: ${long}`);
});
