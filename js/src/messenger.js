import { Node, bytes, decode, decodePosition, decodeStreamPacket, encodePosition, load, maxLinks, peerInfo } from "./core.js";
import { BlobSource, MemorySource, Sink, safeType } from "./files.js";
import { Identity } from "./identity.js";
import { WebBluetoothTransport } from "./webbluetooth.js";

const PEER_UP = 1, PEER_UPDATE = 2, PEER_DOWN = 3, SESSION = 4, MESSAGE = 5, OFFER = 6, CHUNK = 7, RECEIVED = 8, PROGRESS = 9,
  DELIVERED = 10, FAILED = 11, PUBLISH = 12, DATAGRAM = 13, LINK_PEER = 14, LINK_CLOSE = 15, LINK_VERSION = 16, PASSED = 17;
const OUR_VERSION = 2; // of the wire format
const isSmall = (kind, size) => (kind === "text" || kind === "data") && size <= 4 * 1024 * 1024;

/** A message did not arrive. `reason` says why. */
export class TransferFailed extends Error {
  constructor(reason) {
    super(`not delivered: ${reason}`);
    this.name = "TransferFailed";
    this.reason = reason;
  }
}

/** Sends messages, files and published data to nearby devices over a Bluetooth mesh.
 *
 *     const mesh = await Messenger.start({ name: "Ada" });
 *     button.onclick = () => mesh.connect();
 *     for await (const event of mesh.events()) ...
 */
export class Messenger extends EventTarget {
  #identity;
  #name;
  #node;
  #transport;
  #links = new Map(); // number -> { initiator, mtu, closed: when the core gave it up, or 0 }
  #outgoing = new Map(); // transfer -> { source, ok, no }
  #incoming = new Map(); // peer + transfer -> Sink
  #queues = new Set();
  #pending = []; // events copied out of the core, handled after it has returned
  #inbox = [];
  #running = false;
  #driving = false;
  #again = false;
  #timer;
  #unlock;
  #bluetooth = "starting";

  /** Create a messenger and start it. */
  static async start(options) {
    const m = await Messenger.create(options);
    try {
      await m.start();
    } catch (e) {
      await m.close();
      throw e;
    }
    return m;
  }
  /** Create a messenger that does nothing yet, e.g. to add listeners first. */
  static async create({ name, transport = new WebBluetoothTransport(), identity, relay = true, media = true, sensor = false,
    wide = false, autoAcceptLimit = 64 * 1024 * 1024, transferTimeout = 120_000, announceInterval = 30_000 } = {}) {
    if (typeof name !== "string") throw new TypeError("a messenger needs a name");
    await load();
    const m = new Messenger();
    m.#identity = identity ?? (await Identity.load());
    m.#name = name;
    m.#transport = transport;
    m.#node = new Node({
      seed: m.#identity.seed, name, wide, announce: announceInterval, timeout: transferTimeout, autoAccept: Math.min(autoAcceptLimit, 0xffffffff),
      caps: (relay ? 1 : 0) | (media ? 2 : 0) | (sensor ? 4 : 0) | (transport.dials ? 8 : 0),
      event: (e) => m.#capture(e),
      read: (transfer, offset, out) => !!m.#outgoing.get(transfer)?.source.read(offset, out),
    });
    return m;
  }

  get id() { return this.#identity.id; }
  get name() { return this.#name; }
  /** "starting", "on", "off" or "unsupported". */
  get bluetooth() { return this.#bluetooth; }
  get transport() { return this.#transport; }
  /** Let the person pick a device nearby. Call it directly from a click, see WebBluetoothTransport.connect. */
  async connect() { return (await this.#transport.connect?.()) ?? null; }

  async start() {
    if (this.#running) return;
    if (!this.#node) throw new Error("this messenger is closed");
    await this.#lock();
    this.#running = true;
    try {
      await this.#transport.start(this.#host);
    } catch (e) {
      await this.stop();
      throw e;
    }
    this.#drive();
  }
  /** Disconnect. The messenger can be started again. */
  async stop() {
    if (!this.#running) return;
    await this.#transport.stop();
    for (const l of this.#links.keys()) this.#node.linkDown(l);
    this.#links.clear();
    this.#running = false;
    this.#inbox.length = 0;
    clearTimeout(this.#timer);
    this.#unlock?.();
  }
  /** Stop for good: forget the keys, fail what is still being sent and end all event loops. */
  async close() {
    await this.stop();
    for (const x of [...this.#outgoing.keys()]) this.#finish(x, "cancelled");
    for (const s of this.#incoming.values()) s.discard();
    this.#incoming.clear();
    this.#node?.free();
    this.#node = undefined;
    for (const q of this.#queues) q.end();
  }

  rename(name) {
    this.#name = name;
    this.#live.rename(name);
    this.#drive();
  }
  get peers() { return this.#live.peers(); }
  peer(id) { return this.#live.peer(id); }
  neighbors(of) { return this.#live.neighbors(of); }
  get stats() { return { ...this.#live.stats(), links: this.#open.length }; }

  // ---- Sending ----

  async send(to, content, options) {
    await this.post(to, content, options).delivered;
  }
  post(to, content, { kind, mime, name, timeout = 0 } = {}) {
    const isBlob = content instanceof Blob, data = isBlob ? null : bytes(content), size = isBlob ? content.size : data.length;
    mime ??= isBlob ? content.type || "application/octet-stream" : typeof content === "string" ? "text/plain" : "";
    kind ??= !isBlob ? (typeof content === "string" ? "text" : "data") : /^(image|video|audio)\//.exec(mime)?.[1] ?? "file";
    const transfer = this.#live.send(to, kind, mime, name ?? content.name ?? "", size, timeout);
    let ok, no;
    const delivered = new Promise((a, b) => ([ok, no] = [a, b]));
    delivered.catch(() => {}); // nobody has to wait for it
    this.#outgoing.set(transfer, { source: isBlob ? new BlobSource(content, () => this.#drive()) : new MemorySource(data), ok, no });
    this.#drive();
    return { transfer, size, delivered };
  }
  accept(offer) {
    this.#live.accept(offer.from, offer.transfer);
    this.#drive();
  }
  reject(offer) {
    this.#live.reject(offer.from, offer.transfer);
    this.#discard(offer.from, offer.transfer);
    this.#drive();
  }
  cancel(peer, transfer, { outgoing = true } = {}) {
    this.#live.cancel(peer, transfer, outgoing);
    if (outgoing) this.#finish(transfer, "cancelled");
    else this.#discard(peer, transfer);
    this.#drive();
  }
  datagram(to, data, { bulk = false } = {}) {
    try {
      this.#live.datagram(to, bytes(data), bulk);
    } finally {
      this.#drive(); // the first one starts the encryption even though it fails
    }
  }
  sendPosition(to, position) {
    try {
      this.datagram(to, encodePosition(position));
    } catch (e) {
      if (e.code !== -5 && e.code !== -2) throw e; // the next one will make it
    }
  }

  // ---- Publish and subscribe ----

  publish(topic, data, { key, urgent = false } = {}) {
    const result = this.#live.publish(topic, bytes(data), key, urgent);
    queueMicrotask(() => this.#drive()); // the caller must know the number before the first passedOn event
    return result;
  }
  subscribe(pattern) { this.#live.subscribe(pattern); }
  unsubscribe(pattern) { this.#live.unsubscribe(pattern); }
  join(key) { this.#live.join(key); }
  leave(key) { this.#live.leave(key); }

  // ---- Events ----

  /** Everything that happens from now on, starting with the peers already known. */
  events() {
    const waiting = this.#node ? this.peers.map((peer) => ({ type: "peerUp", peer })) : [], readers = [];
    let open = !!this.#node;
    const q = {
      push: (e) => (readers.length ? readers.shift()({ value: e, done: false }) : waiting.push(e)),
      end: () => {
        open = false;
        this.#queues.delete(q);
        for (const r of readers.splice(0)) r({ value: undefined, done: true });
      },
    };
    if (open) this.#queues.add(q);
    return {
      next: async () =>
        waiting.length ? { value: waiting.shift(), done: false }
          : open ? new Promise((r) => readers.push(r)) : { value: undefined, done: true },
      return: async () => {
        waiting.length = 0;
        q.end();
        return { value: undefined, done: true };
      },
      [Symbol.asyncIterator]() { return this; },
    };
  }
  [Symbol.asyncIterator]() { return this.events(); }

  #emit(type, detail) {
    const event = { type, ...detail };
    for (const q of this.#queues) q.push(event);
    this.dispatchEvent(new CustomEvent(type, { detail: event }));
  }

  // ---- What transports see ----

  #host = {
    id: () => this.id,
    /** Register a connection. mtu: the largest frame we can send, 0 if unknown. Returns its number, or null if
     *  no more are possible. */
    linkUp: ({ initiator, mtu = 0 }) => {
      let link = 0;
      while (this.#links.has(link)) link++;
      if (!this.#running || link >= maxLinks()) return null;
      this.#node.linkUp(link, initiator, mtu);
      this.#links.set(link, { initiator, mtu, closed: 0 });
      queueMicrotask(() => this.#drive()); // after the transport has noted the number
      return link;
    },
    linkDown: (link) => {
      if (!this.#links.delete(link)) return;
      this.#node.linkDown(link);
      this.#drive();
    },
    received: (link, frame) => {
      const l = this.#links.get(link);
      if (!l || (l.closed && performance.now() - l.closed < 10_000)) return;
      if (l.closed) { // given up, but the other side still talks to us
        this.#node.linkUp(link, l.initiator, l.mtu);
        l.closed = 0;
      }
      this.#inbox.push(link, frame);
      this.#drive();
    },
    nextFrame: (link) => (this.#isOpen(link) && this.#ready ? this.#node.nextFrame(link) : null),
    isLinked: (id, except) => this.#open.some((l) => l !== except && this.#node.linkPeer(l)?.startsWith(id)),
    bluetooth: (state) => {
      this.#bluetooth = state;
      this.#emit("bluetooth", { state });
    },
    signal: (link, rssi) => {
      const from = this.#isOpen(link) && this.#node.linkPeer(link);
      if (from && rssi < 0) this.#emit("signal", { from, rssi });
    },
  };

  // ---- Engine ----

  get #live() {
    if (!this.#node) throw new Error("this messenger is closed");
    return this.#node;
  }
  #isOpen(link) { return this.#links.get(link)?.closed === 0; }
  get #open() { return [...this.#links.keys()].filter((l) => this.#isOpen(l)); }
  /** False while a file is being read or finished: the core wants its answer at once, so it has to wait. */
  get #ready() {
    for (const o of this.#outgoing.values()) if (!o.source.ready) return false;
    for (const s of this.#incoming.values()) if (!s.ready) return false;
    return true;
  }

  /** Take in what arrived, run timers, hand out events and push out everything that is waiting. */
  #drive() {
    if (!this.#running) return;
    if (this.#driving) {
      this.#again = true;
      return;
    }
    this.#driving = true;
    let wait = 1000;
    try {
      do {
        this.#again = false;
        while (this.#inbox.length && this.#ready) {
          const [link, frame] = this.#inbox.splice(0, 2);
          if (this.#isOpen(link)) this.#node.receive(link, frame);
          this.#drain();
        }
        if (this.#ready) wait = this.#node.tick();
        this.#drain();
        for (const l of this.#open) if (this.#node.pending(l)) this.#transport.flush(l);
        this.#drain();
      } while (this.#again && this.#running);
    } finally {
      this.#driving = false;
    }
    clearTimeout(this.#timer);
    if (this.#running) this.#timer = setTimeout(() => this.#drive(), wait);
  }

  /** Runs inside the core, which tells the sender "delivered" when this has returned. So what arrived is stored here,
   *  and refused if that fails. Everything else waits until the core is done. */
  #capture(e) {
    const { type, peer, transfer, kind, mime, size, data } = e, key = peer + transfer, small = isSmall(kind, size);
    if (type === PROGRESS) { // the core may ask for more in the same call, so the source has to know
      const o = this.#outgoing.get(transfer);
      if (o) o.source.confirmed = e.offset;
    }
    try {
      if (type === MESSAGE) e.body = small ? { data } : { blob: new Blob([data], { type: safeType(mime) }) };
      else if (type === OFFER) this.#incoming.set(key, new Sink(size, () => this.#drive()));
      else if (type === CHUNK) {
        const s = this.#incoming.get(key);
        s.write(e.offset, data);
        e.got = s.got;
      } else if (type === RECEIVED) {
        const s = this.#incoming.get(key);
        e.body = small ? { data: s.bytes() } : { blob: s.blob(safeType(mime)) };
        this.#incoming.delete(key);
      }
    } catch { // the disk or the memory is full
      if (type === MESSAGE) this.#node.reject(peer, transfer);
      else this.#node.cancel(peer, transfer, false);
      Object.assign(e, { type: FAILED, outgoing: false, reason: "unreadable" });
    }
    this.#pending.push(e);
  }
  #drain() {
    while (this.#pending.length) this.#handle(this.#pending.shift());
  }
  #finish(transfer, reason) {
    const o = this.#outgoing.get(transfer);
    this.#outgoing.delete(transfer);
    if (reason) o?.no(new TransferFailed(reason));
    else o?.ok();
  }
  #discard(peer, transfer) {
    const key = peer + transfer;
    this.#incoming.get(key)?.discard();
    this.#incoming.delete(key);
  }

  #handle(e) {
    const { type, peer, transfer, kind, mime, name, size, data } = e;
    switch (type) {
      case PEER_UP:
      case PEER_UPDATE:
        return this.#emit(type === PEER_UP ? "peerUp" : "peerUpdated", {
          peer: this.peer(peer) ?? peerInfo(peer, name, e.caps, e.hops, false),
        });
      case PEER_DOWN: return this.#emit("peerDown", { id: peer });
      case SESSION: return this.#emit("secured", { id: peer });
      case MESSAGE:
      case RECEIVED: {
        const { data = null, blob = null } = e.body, text = data && kind === "text" ? decode(data) : null;
        return this.#emit("message", { from: peer, transfer, kind, mime, name, size, text, data, blob });
      }
      case OFFER: return this.#emit("offer", { from: peer, transfer, kind, mime, name, size, accepted: e.accepted });
      case CHUNK: return this.#emit("receiving", { from: peer, transfer, bytes: e.got, size });
      case PROGRESS: return this.#emit("sending", { to: peer, transfer, bytes: e.offset, size });
      case DELIVERED:
        this.#finish(transfer);
        return this.#emit("delivered", { to: peer, transfer });
      case FAILED:
        if (e.outgoing) this.#finish(transfer, e.reason);
        else this.#discard(peer, transfer);
        return this.#emit("failed", { peer, transfer, outgoing: e.outgoing, reason: e.reason });
      case PUBLISH:
        return this.#emit("published", {
          from: peer, name, topic: e.topic, data, text: decode(data), encrypted: e.encrypted, key: e.key, urgent: e.urgent,
          time: e.time ? e.time * 1000 : null,
        });
      case DATAGRAM: {
        const position = decodePosition(data), packet = position ? null : decodeStreamPacket(data);
        return position ? this.#emit("position", { from: peer, position })
          : packet ? this.#emit("stream", { from: peer, packet })
          : this.#emit("datagram", { from: peer, data });
      }
      case LINK_PEER: return this.#transport.identified?.(e.link, peer);
      case LINK_CLOSE: {
        this.#transport.close?.(e.link);
        if (!this.#isOpen(e.link)) return;
        this.#node.linkDown(e.link); // the transport cannot close it: forget it until something arrives there again
        this.#links.get(e.link).closed = performance.now();
        return;
      }
      case PASSED: return this.#emit("passedOn", { publication: transfer, passedTo: e.offset, to: peer });
      case LINK_VERSION: return this.#emit("otherVersion", { version: e.version, newer: e.version > OUR_VERSION });
    }
  }

  /** Two tabs with the same identity would break each other's connections without any error, so only one may run. */
  async #lock() {
    const locks = globalThis.navigator?.locks;
    if (!locks) return;
    await new Promise((ok, no) => {
      locks.request(`bluetooth-messaging ${this.id}`, { ifAvailable: true }, (lock) => {
        if (!lock) return no(new Error("This identity is already in use, probably in another tab."));
        ok();
        return new Promise((done) => (this.#unlock = done));
      }).catch(ok); // not allowed here, e.g. in a sandboxed frame
    });
  }
}
