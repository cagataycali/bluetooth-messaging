import { within } from "./within.js";

const SERVICE = "deea7eb2-d4b1-4386-bfd9-ff5f948ebb5b";
const RX = "d69cb6c8-0f90-4021-8ccb-ffe38e88db42"; // we write
const TX = "7081a1ba-c1a4-4695-9877-924f7222f23b"; // the phone notifies
const BURST = 8;
const PATIENCE = 10_000; // a browser can leave a promise open for ever when a connection dies without Bluetooth noticing

/** Connects this page to nearby phones and computers. Browsers can only open connections, not accept them, and only
 *  to devices that a person picks in the browser's own list; from there the mesh reaches everyone else. */
export class WebBluetoothTransport extends EventTarget {
  dials = true; // tells other devices to keep the connections that we opened
  #host;
  #devices = new Set();
  #report = (e) => this.#host?.bluetooth(e.value ? "on" : "off");

  /** Whether this browser can do it and, if not, what the person can do about that. */
  static support() {
    const n = globalThis.navigator, agent = n?.userAgent ?? "";
    if (n?.bluetooth) return { supported: true, message: "" };
    const message =
      globalThis.isSecureContext === false ? "Bluetooth only works on pages opened with https:// or from localhost."
        : /iPhone|iPad/.test(agent) || (/Macintosh/.test(agent) && n.maxTouchPoints > 1)
          ? "Browsers on iPhone and iPad can't use Bluetooth. Open this page in Chrome or Edge on a computer or an Android phone."
        : /Linux/.test(agent) && /Chrome/.test(agent) && !/Android/.test(agent)
          ? "Bluetooth is switched off in this browser. Turn on chrome://flags/#enable-experimental-web-platform-features and restart it."
          : "This browser can't use Bluetooth. Open this page in Chrome or Edge on a computer or an Android phone.";
    return { supported: false, message };
  }

  async start(host) {
    this.#host = host;
    const b = globalThis.navigator?.bluetooth;
    if (!b) return host.bluetooth("unsupported");
    b.addEventListener?.("availabilitychanged", this.#report);
    host.bluetooth((await b.getAvailability?.()) === false ? "off" : "on");
  }
  stop() {
    globalThis.navigator?.bluetooth?.removeEventListener?.("availabilitychanged", this.#report);
    for (const d of [...this.#devices]) this.#forget(d);
    this.#host = undefined;
  }

  /** Let the person pick a device and connect to it. Call it directly from a click. Resolves to the device's entry in
   *  `devices`, or null if the list was closed. A lost connection is opened again for as long as the page is open. */
  async connect() {
    const { supported, message } = WebBluetoothTransport.support();
    if (!supported) throw new Error(message);
    if (!this.#host) throw new Error("start the messenger before connecting");
    let device;
    try {
      device = await navigator.bluetooth.requestDevice({ filters: [{ services: [SERVICE] }] });
    } catch (e) {
      if (e.name !== "NotFoundError") throw e;
      // The same error means "closed the list" and "there is no Bluetooth".
      if ((await navigator.bluetooth.getAvailability?.()) === false) throw new Error("Bluetooth is off. Turn it on and try again.");
      return null;
    }
    let d = [...this.#devices].find((x) => x.device === device);
    if (d) this.#forget(d); // picked again because it did not come back by itself
    d = { device, state: "connecting", line: null, peer: null, tries: 0, opening: false };
    d.onlost = () => { if (!d.opening && d.state === "connected") this.#retry(d); };
    device.addEventListener("gattserverdisconnected", d.onlost);
    this.#devices.add(d);
    for (let attempt = 1; ; attempt++) {
      try {
        await this.#open(d);
        return this.#entry(d);
      } catch (e) {
        if (this.#devices.has(d) && attempt < 3) continue; // the first attempt often fails for no reason
        this.#forget(d);
        throw new Error(`could not connect to ${device.name ?? "the device"}: ${e.message}`);
      }
    }
  }
  /** Close the connection to a device, or all of them. */
  disconnect(id) {
    for (const d of [...this.#devices]) if (id === undefined || d.device.id === id) this.#forget(d);
  }
  get devices() { return [...this.#devices].map((d) => this.#entry(d)); }

  #entry(d) { return { id: d.device.id, name: d.device.name ?? "", state: d.state, peer: d.peer }; }
  #set(d, state) {
    d.state = state;
    this.dispatchEvent(new Event("change"));
  }

  async #open(d) {
    const gatt = d.device.gatt;
    d.opening = true;
    try {
      const server = await gatt.connect(); // this one may take as long as it wants: the device can be away
      const service = await within(PATIENCE, server.getPrimaryService(SERVICE));
      const rx = await within(PATIENCE, service.getCharacteristic(RX)), tx = await within(PATIENCE, service.getCharacteristic(TX));
      const alive = () => this.#devices.has(d) && gatt.connected;
      if (!alive()) throw new Error("the connection was closed");
      // The link exists before the first notification can arrive, so that no announcement gets lost. Browsers do not
      // say how long a write may be; mtu 0 makes the core measure it.
      const link = this.#host.linkUp({ initiator: true, mtu: 0 });
      if (link === null) throw new Error("there are too many connections already");
      // Every connection gets an object of its own, so that nothing left over from the last one can disturb it.
      const line = (d.line = { link, rx, ready: false, writing: false, unconfirmed: 0, errors: 0 });
      tx.addEventListener("characteristicvaluechanged", () => {
        const v = tx.value;
        if (d.line === line) this.#host.received(link, new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice());
      });
      await within(PATIENCE, tx.startNotifications());
      if (!alive()) throw new Error("the connection was closed");
      line.ready = true;
      this.#set(d, "connected");
      this.flush(link);
    } catch (e) {
      this.#unlink(d);
      gatt.disconnect();
      throw e;
    } finally {
      d.opening = false;
    }
  }
  /** Open the connection again, whether or not Bluetooth has noticed that the old one is gone. */
  #retry(d) {
    this.#unlink(d);
    this.#set(d, "reconnecting");
    d.device.gatt.disconnect();
    clearTimeout(d.timer);
    d.timer = setTimeout(() => this.#open(d).catch(() => this.#devices.has(d) && this.#retry(d)), Math.min(30, 2 ** d.tries++) * 1000);
  }
  #unlink(d) {
    const line = d.line;
    d.line = null;
    if (line) this.#host?.linkDown(line.link);
  }
  #forget(d) {
    if (!this.#devices.delete(d)) return;
    clearTimeout(d.timer);
    d.device.removeEventListener("gattserverdisconnected", d.onlost);
    this.#unlink(d);
    d.device.gatt.disconnect();
    this.dispatchEvent(new Event("change"));
  }

  flush(link) {
    for (const d of this.#devices) if (d.line?.link === link) this.#write(d, d.line);
  }
  async #write(d, line) {
    if (!line.ready || line.writing) return;
    line.writing = true;
    try {
      for (let frame; d.line === line && (frame = this.#host.nextFrame(line.link)); ) {
        // Some systems drop what does not fit into their buffer without telling. So after a few frames one has to be
        // confirmed by the other device, which then has taken the earlier ones too. Never the core's measuring
        // frames (bit 0x20): a confirmed write may have any length, so it would measure nothing.
        const measuring = frame[0] & 0x20, confirm = ++line.unconfirmed >= BURST && !measuring;
        if (confirm) line.unconfirmed = 0;
        try {
          await within(PATIENCE, confirm ? line.rx.writeValueWithResponse(frame) : line.rx.writeValueWithoutResponse(frame));
          line.errors = 0;
        } catch (e) {
          // One lost frame does not matter, the mesh repeats what is important. A dead connection does.
          const dead = e.name === "TimeoutError" || (!measuring && ++line.errors >= 5);
          if (dead && d.line === line) this.#retry(d);
        }
      }
    } finally {
      line.writing = false;
    }
  }
  /** The mesh has a better connection to the same device, or this one is dead. */
  close(link) {
    for (const d of [...this.#devices]) {
      if (d.line?.link !== link) continue;
      if (d.peer && this.#host.isLinked(d.peer, link)) this.#forget(d);
      else if (!d.opening) this.#retry(d);
    }
  }
  identified(link, peer) {
    for (const d of this.#devices) {
      if (d.line?.link !== link) continue;
      d.peer = peer;
      d.tries = 0; // only now: a device that connects but never answers is tried less and less often
      this.dispatchEvent(new Event("change"));
    }
  }
}
