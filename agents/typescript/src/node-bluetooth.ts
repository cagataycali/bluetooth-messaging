/** Bluetooth for Node: finds devices that offer the messaging service and connects to them (central role). Node has no
 *  maintained package that also accepts connections, so two of these only meet through a phone or a Python peer. */
import type { Characteristic, Noble, Peripheral } from "@stoprocent/noble";
import type { Transport, TransportHost } from "bluetooth-messaging";

const SERVICE = "deea7eb2d4b14386bfd9ff5f948ebb5b";
const RX = "d69cb6c80f9040218ccbffe38e88db42"; // we write
const TX = "7081a1bac1a446959877924f7222f23b"; // the other side notifies
const BURST = 8, MAX_CONNECTIONS = 6, CONNECT_TIMEOUT = 20_000;

interface Device {
  peripheral: Peripheral;
  link: number | null;
  rx?: Characteristic;
  writing: boolean;
  unconfirmed: number;
}

export class NodeBluetoothTransport implements Transport {
  readonly dials = true; // tells other devices to keep the connections that we opened
  #noble?: Noble;
  #host?: TransportHost;
  #devices = new Map<string, Device>();
  #peers = new Map<string, string>(); // Bluetooth device -> peer, once known
  #retryAt = new Map<string, number>();
  #failures = new Map<string, number>();
  #timer?: NodeJS.Timeout;
  #connecting = false;
  #connected: string[];
  #restoring?: string;
  #scanning = false;
  #phase = 0;

  /** noble: one with other settings, or a stand-in for tests. */
  constructor(noble?: Noble, connected: string[] = []) {
    this.#noble = noble;
    this.#connected = connected.slice(0, MAX_CONNECTIONS);
  }
  async start(host: TransportHost): Promise<void> {
    this.#host = host;
    // On Linux noble would open the adapter itself, which needs root and disturbs other programs. This way it asks
    // the system's Bluetooth service.
    if (process.platform === "linux") process.env.NOBLE_BINDINGS ??= "dbus";
    const noble = (this.#noble ??= (await import("@stoprocent/noble")).default as unknown as Noble);
    noble.on("stateChange", this.#state);
    noble.on("discover", this.#consider);
    if (noble.state !== "unknown") this.#state(noble.state);
    this.#timer = setInterval(() => this.#housekeeping(), 2000);
  }
  async stop(): Promise<void> {
    clearInterval(this.#timer);
    const noble = this.#noble;
    this.#host = undefined;
    if (this.#restoring) noble?.cancelConnect(this.#restoring);
    noble?.removeListener("stateChange", this.#state);
    noble?.removeListener("discover", this.#consider);
    if (this.#scanning) noble?.stopScanning(() => {});
    this.#scanning = false;
    for (const d of this.#devices.values()) d.peripheral.disconnect();
    if (this.#devices.size) await new Promise((r) => setTimeout(r, 200)); // let the disconnects go out
    this.#devices.clear();
  }

  #state = (state: string): void => {
    this.#host?.bluetooth(state === "poweredOn" ? "on" : state === "unsupported" ? "unsupported" : state === "unknown" ? "starting" : "off");
    if (state === "poweredOn") {
      this.#scan(true);
      void this.#restore();
      return;
    }
    this.#scanning = false;
    for (const d of [...this.#devices.values()]) this.#drop(d, false);
  };
  // CoreBluetooth may already have links for another app. Noble emits a
  // discovery event while connecting by system ID. Do not dial that event twice.
  async #restore(): Promise<void> {
    if (this.#connecting || !this.#host || !this.#connected.length ||
        this.#devices.size >= MAX_CONNECTIONS || this.#noble?.state !== "poweredOn") return;
    const id = this.#connected.shift()!;
    const noble = this.#noble!;
    if (!this.#devices.has(id.replaceAll("-", "").toLowerCase())) {
      this.#connecting = true;
      this.#restoring = id;
      const timer = setTimeout(() => noble.cancelConnect(id), CONNECT_TIMEOUT);
      try {
        const p = await noble.connectAsync(id);
        clearTimeout(timer);
        this.#restoring = undefined;
        if (!this.#host || noble.state !== "poweredOn") p.disconnect();
        else await this.#connect(p, true);
      } catch { /* a stale system connection is harmless, discovery continues */ }
      finally { clearTimeout(timer); this.#restoring = undefined; this.#connecting = false; }
    }
    void this.#restore();
  }
  /** Scanning shares the radio with our connections, so a connected device scans only a quarter of the time. */
  #housekeeping(): void {
    this.#phase = (this.#phase + 1) % 8;
    if (this.#noble?.state === "poweredOn") void this.#restore();
    if (this.#noble?.state !== "poweredOn" || this.#connecting) return;
    const want = !this.#devices.size || this.#phase < 2;
    if (want !== this.#scanning || (want && this.#phase % 4 === 0)) this.#scan(want); // starting again reports known devices again
  }
  #scan(on: boolean): void {
    this.#scanning = on;
    if (on) this.#noble!.startScanning([SERVICE], false, () => {});
    else this.#noble!.stopScanning(() => {});
  }

  #consider = (p: Peripheral): void => {
    const host = this.#host;
    if (!host || this.#connecting || this.#devices.has(p.id) || this.#devices.size >= MAX_CONNECTIONS) return;
    if ((this.#retryAt.get(p.id) ?? 0) > Date.now()) return;
    // The advertised name is the start of the peer ID.
    const name = p.advertisement.localName, peer = this.#peers.get(p.id) ?? (name?.length === 8 ? name : undefined);
    if (peer && (host.id().startsWith(peer) || host.isLinked(peer))) return;
    void this.#connect(p);
  };
  async #connect(p: Peripheral, connected = false): Promise<void> {
    const d: Device = { peripheral: p, link: null, writing: false, unconfirmed: 0 };
    this.#devices.set(p.id, d);
    this.#connecting = true;
    p.once("disconnect", () => this.#drop(d, d.link === null));
    const timer = setTimeout(() => (p.state === "connecting" ? p.cancelConnect() : p.disconnect()), CONNECT_TIMEOUT);
    try {
      if (!connected) await p.connectAsync();
      const { characteristics } = await p.discoverSomeServicesAndCharacteristicsAsync([SERVICE], [RX, TX]);
      const rx = characteristics.find((c) => c.uuid === RX), tx = characteristics.find((c) => c.uuid === TX);
      if (!rx || !tx) throw new Error("the device does not offer the messaging service");
      // The link exists before the first notification can arrive. An unknown size (0) is measured by the core.
      const link = this.#host?.linkUp({ initiator: true, mtu: Math.min(p.mtu ?? 0, 512) }) ?? null;
      if (link === null) throw new Error("no more connections possible");
      d.link = link;
      tx.on("data", (data: Buffer) => { if (d.link === link) this.#host?.received(link, new Uint8Array(data)); });
      await tx.subscribeAsync();
      d.rx = rx;
      this.#failures.delete(p.id);
      this.flush(link);
    } catch {
      this.#drop(d, true);
      if (p.state !== "disconnected") p.disconnect();
    } finally {
      clearTimeout(timer);
      this.#connecting = false;
    }
  }
  #drop(d: Device, failed: boolean): void {
    const { id } = d.peripheral, { link } = d;
    if (this.#devices.get(id) !== d) return;
    this.#devices.delete(id);
    d.link = null;
    d.rx = undefined;
    const n = failed ? (this.#failures.get(id) ?? 0) + 1 : 0;
    this.#failures.set(id, n);
    this.#retryAt.set(id, Date.now() + (failed ? Math.min(60, 2 ** n) : 1) * 1000);
    if (link !== null) this.#host?.linkDown(link);
  }

  flush(link: number): void {
    for (const d of this.#devices.values()) if (d.link === link) void this.#write(d, link);
  }
  async #write(d: Device, link: number): Promise<void> {
    if (d.writing || !d.rx) return;
    d.writing = true;
    try {
      for (let frame; d.rx && d.link === link && (frame = this.#host?.nextFrame(link)); ) {
        // The system drops what does not fit into its buffer without telling. So every few frames one has to be
        // confirmed by the other device, which then has taken the earlier ones too. Never the core's measuring
        // frames (bit 0x20): a confirmed write may have any length, so it would measure nothing.
        const confirm = !(frame[0]! & 0x20) && ++d.unconfirmed >= BURST;
        if (confirm) d.unconfirmed = 0;
        await d.rx.writeAsync(Buffer.from(frame), !confirm).catch(() => {}); // the mesh repeats what is important
      }
    } finally {
      d.writing = false;
    }
  }
  /** The mesh has a better connection to the same device. */
  close(link: number): void {
    for (const d of this.#devices.values()) {
      if (d.link !== link) continue;
      this.#drop(d, false);
      this.#retryAt.set(d.peripheral.id, Date.now() + 30_000);
      d.peripheral.disconnect();
    }
  }
  identified(link: number, peer: string): void {
    for (const d of this.#devices.values()) if (d.link === link) this.#peers.set(d.peripheral.id, peer);
  }
}
