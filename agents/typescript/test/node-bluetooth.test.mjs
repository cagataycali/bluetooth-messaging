// The Bluetooth part of the Node version with a stand-in for noble, so without a radio: finding, connecting, sending, coming back.
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { test } from "node:test";
import { Identity, Messenger } from "bluetooth-messaging";
import { NodeBluetoothTransport } from "../dist/index.js";
import { pause, until } from "./helpers.mjs";

/** What a phone does: it accepts the connection. */
class Phone extends EventEmitter {
  writes = [];
  link = null;
  state = "disconnected";
  refuse = 0;
  constructor(mtu) { super(); Object.assign(this, { mtu, id: "device-1", advertisement: { localName: "" } }); }

  // as a transport
  start(host) { this.host = host; this.advertisement.localName = host.id().slice(0, 8); }
  stop() {}
  flush(link) { for (let f; this.notifying && (f = this.host.nextFrame(link)); ) this.tx.emit("data", Buffer.from(f)); }

  // as noble shows it
  async connectAsync() {
    if (this.refuse-- > 0) throw new Error("out of range");
    this.state = "connected";
  }
  async discoverSomeServicesAndCharacteristicsAsync() {
    const rx = {
      uuid: "d69cb6c80f9040218ccbffe38e88db42",
      writeAsync: async (data, withoutResponse) => {
        await pause(0);
        this.writes.push({ measuring: !!(data[0] & 0x20), confirmed: !withoutResponse });
        if (this.link !== null) this.host.received(this.link, new Uint8Array(data));
      },
    };
    this.tx = Object.assign(new EventEmitter(), {
      uuid: "7081a1bac1a446959877924f7222f23b",
      subscribeAsync: async () => {
        this.notifying = true;
        this.link = this.host.linkUp({ initiator: false, mtu: this.mtu ?? 0 });
      },
    });
    return { characteristics: [rx, this.tx] };
  }
  disconnect() {
    if (this.state === "disconnected") return;
    this.state = "disconnected";
    this.notifying = false;
    if (this.link !== null) this.host.linkDown(this.link);
    this.link = null;
    this.emit("disconnect");
  }
}
class Noble extends EventEmitter {
  state = "unknown";
  constructor(...phones) { super(); this.phones = phones; }
  startScanning(services, repeated, done) {
    assert.deepEqual(services, ["deea7eb2d4b14386bfd9ff5f948ebb5b"]);
    done();
    setImmediate(() => this.phones.forEach((p) => p.state === "disconnected" && this.emit("discover", p)));
  }
  stopScanning(done) { done(); }
  turn(state) {
    if (state !== "poweredOn") this.phones.forEach((p) => p.disconnect());
    this.emit("stateChange", (this.state = state));
  }
}

async function connection(t, mtu) {
  const phone = new Phone(mtu), noble = new Noble(phone), got = [], states = [];
  const ada = await Messenger.start({ name: "Ada", transport: phone, identity: await Identity.create() });
  ada.addEventListener("message", ({ detail }) => got.push(detail.text));
  const me = await Messenger.create({ name: "Kitchen", transport: new NodeBluetoothTransport(noble), identity: await Identity.create() });
  me.addEventListener("message", ({ detail }) => got.push(detail.text));
  me.addEventListener("bluetooth", ({ detail }) => states.push(detail.state));
  t.after(() => Promise.all([me.close(), ada.close()]));
  await me.start();
  phone.refuse = 1; // the first attempt fails, a later one works
  noble.turn("poweredOn");
  await until(() => me.peers.length && ada.peers.length, 15_000);

  const long = "x".repeat(14_000);
  await me.send(ada.id, long, { timeout: 10_000 });
  await ada.send(me.id, "hello", { timeout: 10_000 });
  await until(() => got.length === 2);
  assert.deepEqual(got, [long, "hello"]);
  const confirmed = phone.writes.filter((w) => w.confirmed).length;
  assert.ok(confirmed >= Math.floor(phone.writes.filter((w) => !w.measuring).length / 8) && confirmed < phone.writes.length / 4);
  assert.ok(!phone.writes.some((w) => w.measuring && w.confirmed));

  phone.disconnect(); // out of range for a moment
  await until(() => phone.link !== null, 15_000);
  await me.send(ada.id, "back again", { timeout: 10_000 });
  await until(() => got.length === 3);

  noble.turn("poweredOff");
  noble.turn("poweredOn");
  assert.deepEqual(states.slice(-3), ["on", "off", "on"]);
  await until(() => phone.state === "connected", 15_000);
  await me.close();
  assert.equal(phone.state, "disconnected");
}
test("Bluetooth with a stand-in for noble", { concurrency: true }, (t) => Promise.all([
  t.test("182 bytes per packet", (t) => connection(t, 182)),
  t.test("a size that nobody tells, as on Linux", (t) => connection(t, null)),
]));

test("an already-connected Mac phone can join without advertising or a second dial", async (t) => {
  const phone = new Phone(182), noble = new Noble(), dialed = [];
  const original = phone.connectAsync.bind(phone);
  let connects = 0;
  phone.connectAsync = () => { connects++; return original(); };
  noble.connectAsync = async (id) => {
    dialed.push(id);
    if (id === "stale") throw new Error("gone");
    noble.emit("discover", phone);
    await phone.connectAsync();
    return phone;
  };
  const ada = await Messenger.start({ name: "Ada", transport: phone, identity: await Identity.create() });
  const transport = new NodeBluetoothTransport(noble, ["stale", phone.id]);
  const host = await Messenger.start({ name: "Tin", transport, identity: await Identity.create() });
  t.after(() => Promise.all([host.close(), ada.close()]));
  noble.turn("poweredOn");
  await until(() => host.peer(ada.id));
  assert.deepEqual(dialed, ["stale", phone.id]);
  assert.equal(connects, 1);
});
