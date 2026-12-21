// WebBluetoothTransport against an imitation of the browser's Bluetooth API, with a real Messenger as the phone.
// The imitation behaves like the awkward systems: writes that are too long or too many vanish without an error.
import assert from "node:assert/strict";
import { test } from "node:test";
import { Identity, Messenger, WebBluetoothTransport } from "../dist/btm.mjs";
import { next, pause, random, until } from "./helpers.mjs";

const SERVICE = "deea7eb2-d4b1-4386-bfd9-ff5f948ebb5b";

/** The phone's side: accepts a connection and notifies. */
class Phone {
  start(host) { this.host = host; host.bluetooth("on"); }
  stop() {}
  flush(link) { for (let f; link === this.link && (f = this.host.nextFrame(link)); ) this.notify?.(f); }
}

function imitate(phone, { mtu = 185, buffer = 20 } = {}) {
  const log = { hang: false, confirmed: 0, unconfirmed: 0, dropped: 0, connects: 0, failConnects: 0, atOnce: 0 };
  let queue = [], busy = false;
  const arrive = () => { for (const f of queue.splice(0)) if (phone.link !== undefined) phone.host.received(phone.link, f); };
  const operation = async (work) => { // browsers refuse a second operation while one is running
    assert.ok(!busy, "two operations at once");
    busy = true;
    if (log.hang) await new Promise(() => {});
    await pause(1);
    busy = false;
    if (!device.gatt.connected) throw new DOMException("GATT Server is disconnected", "NetworkError");
    return work();
  };
  const rx = {
    writeValueWithoutResponse: (f) => operation(() => {
      log.unconfirmed++;
      if (f.length > mtu || queue.length >= buffer) return void log.dropped++;
      queue.push(f.slice());
      log.atOnce = Math.max(log.atOnce, queue.length);
      setTimeout(arrive, 15);
    }),
    writeValueWithResponse: (f) => operation(async () => {
      log.confirmed++;
      assert.ok(f.length <= mtu);
      arrive();
      phone.host.received(phone.link, f.slice());
    }),
  };
  const tx = new EventTarget();
  tx.startNotifications = () => operation(() => {
    phone.notify = (f) => setTimeout(() => {
      const padded = new Uint8Array([9, ...f, 9]); // browsers may hand out a view into a larger buffer
      tx.value = new DataView(padded.buffer, 1, f.length);
      tx.dispatchEvent(new Event("characteristicvaluechanged"));
    }, 1);
    phone.link = phone.host.linkUp({ initiator: false, mtu });
  });
  const service = { getCharacteristic: (id) => operation(() => (id.startsWith("d69c") ? rx : tx)) };
  const device = new EventTarget();
  const drop = () => {
    if (!device.gatt.connected) return;
    device.gatt.connected = busy = log.hang = false;
    queue = [];
    if (phone.link !== undefined) phone.host.linkDown(phone.link);
    phone.link = phone.notify = undefined;
    device.dispatchEvent(new Event("gattserverdisconnected"));
  };
  Object.assign(device, { id: "device-1", name: "1a2b3c4d" });
  device.gatt = {
    connected: false, disconnect: drop,
    async connect() {
      log.connects++;
      if (log.failConnects-- > 0) throw new DOMException("Connection attempt failed.", "NetworkError");
      this.connected = true;
      return { getPrimaryService: async (id) => (assert.equal(id, SERVICE), service) };
    },
  };
  const bluetooth = new EventTarget();
  bluetooth.getAvailability = async () => !log.off;
  bluetooth.requestDevice = async ({ filters }) => {
    assert.deepEqual(filters, [{ services: [SERVICE] }]);
    if (log.cancel) throw new DOMException("User cancelled the requestDevice() chooser.", "NotFoundError");
    return device;
  };
  Object.defineProperty(navigator, "bluetooth", { value: bluetooth, configurable: true });
  return { log, drop };
}

async function pair(t, options) {
  const phone = new Phone(), { log, drop } = imitate(phone, options);
  const ben = await Messenger.start({ name: "Ben", transport: phone, identity: await Identity.create() });
  const ada = await Messenger.start({ name: "Ada", identity: await Identity.create() }); // WebBluetoothTransport is the default
  t.after(() => Promise.all([ada.close(), ben.close()]));
  return { ada, ben, log, drop };
}

test("connect, measure the frame size, send both ways without losing writes", async (t) => {
  const { ada, ben, log } = await pair(t);
  assert.equal(ada.bluetooth, "on");
  assert.equal((await ada.connect()).state, "connected");
  await until(() => ada.peers.length && ben.peers.length);
  assert.equal(ada.transport.devices[0].peer, ben.id);
  await until(() => log.dropped === 2); // the measuring frames of 512 and 244 bytes do not fit into 185
  const data = random(30_000);
  const got = next(ben, "message");
  await ada.send(ben.id, data);
  assert.deepEqual((await got).data, data);
  await ben.send(ada.id, data);
  assert.equal(log.dropped, 2);
  assert.ok(log.atOnce <= 8, `${log.atOnce} writes waited at once`);
  assert.ok(log.confirmed > 10 && log.unconfirmed > 6 * log.confirmed);
});

test("a lost connection comes back by itself", async (t) => {
  const { ada, ben, log, drop } = await pair(t);
  const states = [];
  ada.transport.addEventListener("change", () => states.push(ada.transport.devices[0]?.state));
  await ada.connect();
  await ada.send(ben.id, "one");
  drop();
  assert.equal(ada.transport.devices[0].state, "reconnecting");
  assert.equal(ada.stats.links, 0);
  await ada.send(ben.id, "two"); // waits for the connection
  assert.equal(log.connects, 2);
  assert.deepEqual([...new Set(states)], ["connected", "reconnecting"]);
  ada.transport.disconnect();
  await pause(1200);
  assert.deepEqual([ada.transport.devices.length, log.connects], [0, 2]); // closed on purpose: stays closed
});

test("failed attempts and a closed list", async (t) => {
  const { ada, log } = await pair(t);
  log.cancel = true;
  assert.equal(await ada.connect(), null);
  log.off = true;
  await assert.rejects(ada.connect(), /Bluetooth is off/);
  log.off = log.cancel = false;
  log.failConnects = 2;
  assert.equal((await ada.connect()).state, "connected");
  ada.transport.disconnect();
  log.failConnects = 3;
  await assert.rejects(ada.connect(), /could not connect to 1a2b3c4d/);
  assert.equal(ada.transport.devices.length, 0);
});

test("a connection that is dead without anybody noticing is replaced", async (t) => {
  const { ada, ben, log } = await pair(t);
  await ada.connect();
  await ada.send(ben.id, "one");
  log.hang = true; // writes wait for ever from now on, and the browser still says "connected"
  const started = Date.now();
  await ada.send(ben.id, "two");
  assert.ok(Date.now() - started >= 10_000);
  assert.equal(log.connects, 2);

  ada.transport.close(0); // the core has found out: nothing arrives any more
  assert.deepEqual([ada.transport.devices[0].state, ada.stats.links], ["reconnecting", 0]);
  await ada.send(ben.id, "three");
  assert.equal(log.connects, 3);
});
