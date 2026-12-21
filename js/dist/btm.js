// Bluetooth messaging for browsers and Node. Made by build.py from src/; do not edit.
// MIT licence, Copyright (c) 2026 cagataycali. The cryptography is Monocypher, by Loup Vaillant and others, CC0.
var BluetoothMessaging = (() => {
"use strict";
// The C core as WebAssembly. One instance serves every Messenger in the program.

const decoder = new TextDecoder();
const encoder = new TextEncoder();
const decode = (data) => decoder.decode(data);
const KINDS = ["data", "text", "image", "video", "audio", "file", "data"];
const REASONS = ["none", "rejected", "cancelled", "timeout", "peerRestarted", "busy", "unreadable"];
const ERRORS = {
  [-1]: "invalid argument", [-2]: "too much at once, try again shortly", [-3]: "too big", [-4]: "not found",
  [-5]: "encryption is being set up, try again shortly",
};
const FRAME_MAX = 512, ID_LEN = 16;

/** The core refused something. `code` is the btm_result. */
class MeshError extends Error {
  constructor(code) {
    super(ERRORS[code] ?? `error ${code}`);
    this.name = "MeshError";
    this.code = code;
  }
}
const check = (r) => {
  if (r < 0) throw new MeshError(r);
  return r;
};

let wasm, heap = new Uint8Array(), scratch = 0, args = 0, top = 0, found, loading;
const nodes = new Map(), spare = new Map();

/** Memory of the core. Growing it replaces the buffer, so never keep the result. */
const mem = () => (heap.buffer === need().memory.buffer ? heap : (heap = new Uint8Array(wasm.memory.buffer)));
const cstring = (at) => decode(mem().subarray(at, mem().indexOf(0, at)));

/** Load the core. Messenger.create and Identity do it for you; call it yourself to use the plain functions before
 *  that. It is part of this file (CORE, put in by build.py); to load btm.wasm separately, pass its URL, its bytes
 *  or a WebAssembly.Module. */
function load(source) {
  return (loading ??= instantiate(source).catch((e) => {
    loading = undefined;
    throw e;
  }));
}

const unpack = (base64) => new Response(
  new Blob([Uint8Array.from(atob(base64), (c) => c.charCodeAt(0))]).stream().pipeThrough(new DecompressionStream("deflate-raw")),
).arrayBuffer();

async function instantiate(source) {
  if (typeof source === "string" || source instanceof URL) {
    const r = await fetch(source);
    if (!r.ok) throw new Error(`cannot load ${source}: ${r.status}`);
    source = await r.arrayBuffer();
  }
  source ??= await unpack(CORE);
  const module = source instanceof WebAssembly.Module ? source : await WebAssembly.compile(source);
  wasm = (await WebAssembly.instantiate(module, { env: imports })).exports;
  wasm._initialize();
  scratch = args = wasm.scratch();
  top = wasm.__heap_base.value;
}

function need() {
  if (!wasm) throw new Error("call `await load()` first");
  return wasm;
}

/** Blocks are only ever a node or a jitter buffer, so one list of free blocks per size is enough. */
function alloc(size) {
  const free = spare.get(size)?.pop();
  if (free) return free;
  const at = (top + 15) & ~15;
  top = at + size;
  const missing = top - wasm.memory.buffer.byteLength;
  if (missing > 0) wasm.memory.grow(Math.ceil(missing / 65536));
  return at;
}
function release(at, size) {
  mem().fill(0, at, at + size);
  if (!spare.has(size)) spare.set(size, []);
  spare.get(size).push(at);
}

/** Copy arguments into the scratch area one after the other and return their addresses. */
function put(...values) {
  let at = args;
  return values.map((a) => {
    const here = at;
    mem().set(a, here);
    at = (here + a.length + 7) & ~7;
    return here;
  });
}
/** The core cuts long names itself, between two characters. */
const zero = (s) => {
  const b = encoder.encode(s).subarray(0, 255), out = new Uint8Array(b.length + 1);
  out.set(b);
  return out;
};
const bytes = (data) =>
  typeof data === "string" ? encoder.encode(data)
    : data instanceof Uint8Array ? data
    : ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
    : data instanceof ArrayBuffer ? new Uint8Array(data)
    : fail("expected a string, an ArrayBuffer or a typed array");
function fail(why) {
  throw new TypeError(why);
}

const hexAt = (at) => hex(mem().subarray(at, at + ID_LEN));
const hex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
const isId = (id) => /^[0-9a-f]{32}$/i.test(id);
function rawId(id) {
  if (!isId(id)) fail("a peer ID has 32 hex digits");
  return Uint8Array.from(id.match(/../g), (x) => parseInt(x, 16));
}
const key = (k) => (k instanceof Uint8Array && k.length === 32 ? k : fail("a channel key is a Uint8Array of 32 bytes"));

// Wrapping 32-bit milliseconds that go on while the computer sleeps: the core then announces us at once and gives
// everybody time to be heard again. On some systems performance.now() stands still during sleep. Date.now() does not,
// but it can be set, so it only counts where it has run ahead by more than two seconds since the last call.
let slept = 0, ahead = Date.now() - performance.now();
function now() {
  const t = performance.now(), gap = Date.now() - t - ahead;
  ahead += gap;
  if (gap > 2000) slept += gap;
  return (t + slept) >>> 0;
}

const imports = {
  random: (at, len) => void crypto.getRandomValues(mem().subarray(at, at + len)),
  now,
  read: (user, transfer, offset, at, len) => (nodes.get(user).read(transfer >>> 0, offset, mem().subarray(at, at + len)) ? 0 : -1),
  // Copy everything now: the pointers die with this call.
  event(user, type, peer, link, transfer, kind, hops, reason, outgoing, accepted, encrypted, caps, size, offset, data, len,
    name, mime, topic, channelKey, time, urgent, version) {
    args = scratch + 2048; // the call that led here still uses its arguments
    nodes.get(user).event({
      type, peer: hexAt(peer), link, transfer: transfer >>> 0, kind: KINDS[kind] ?? "data", hops, reason: REASONS[reason] ?? "none",
      outgoing: !!outgoing, accepted: !!accepted, encrypted: !!encrypted, caps, size, offset, data: mem().slice(data, data + len),
      name: cstring(name), mime: cstring(mime), topic: cstring(topic), key: channelKey ? mem().slice(channelKey, channelKey + 32) : null,
      time: time >>> 0, urgent: !!urgent, version,
    });
    args = scratch;
  },
  peer: (id, name, caps, hops, secure) => found.push(peerInfo(hexAt(id), cstring(name), caps, hops, !!secure)),
  packet: (codec, flags, stream, seq, data, len) =>
    (found = { codec: CODECS[codec] ?? codec, stream, seq, data: mem().slice(data, data + len), ...flagsOf(flags) }),
  position: (hasFix, latitude, longitude, accuracy, age, hasSignal, signal, stopped) =>
    (found = {
      fix: hasFix ? { latitude, longitude, accuracy: Math.round(accuracy * 10) / 10, age } : null,
      signal: hasSignal ? signal : null, stopped: !!stopped,
    }),
};

const peerInfo = (id, name, caps, hops, secure) =>
  ({ id, name, hops, secure, relay: !!(caps & 1), media: !!(caps & 2), sensor: !!(caps & 4) });

/** Thin wrapper around one btm_node. `event` and `read` are called from inside the core: they must not throw, and only
 *  `event` may call back, with `reject` or `cancel`. */
class Node {
  constructor({ seed, name, caps, wide, announce, timeout, autoAccept, event, read }) {
    need();
    this.event = event;
    this.read = read;
    this.size = wasm.btm_node_size();
    this.at = alloc(this.size);
    nodes.set(this.at, this);
    const seconds = Math.floor(Date.now() / 1000); // lets others tell our packets from recordings
    check(wasm.init(this.at, ...put(seed, zero(name)), caps, announce, timeout, autoAccept, seconds > 1.7e9 ? seconds : 0)); // before 2024: not set
    wasm.btm_set_wide(this.at, wide ? 1 : 0);
  }
  free() {
    if (!this.at) return;
    nodes.delete(this.at);
    release(this.at, this.size); // this also erases the keys
    this.at = 0;
  }
  rename(name) { wasm.btm_set_name(this.at, ...put(zero(name))); }
  tick() { return wasm.btm_tick(this.at) >>> 0; }
  linkUp(link, initiator, mtu) { check(wasm.btm_link_up(this.at, link, initiator ? 1 : 0, mtu)); }
  linkDown(link) { wasm.btm_link_down(this.at, link); }
  receive(link, frame) { if (frame.length <= FRAME_MAX) wasm.btm_link_rx(this.at, link, ...put(frame), frame.length); }
  nextFrame(link) {
    const n = wasm.btm_link_next(this.at, link, scratch);
    return n ? mem().slice(scratch, scratch + n) : null;
  }
  pending(link) { return !!wasm.btm_link_pending(this.at, link); }
  linkPeer(link) { return wasm.btm_link_peer(this.at, link, scratch) ? null : hexAt(scratch); }
  send(to, kind, mime, name, size, timeout) {
    const [a, b, c] = put(rawId(to), zero(mime), zero(name)), k = KINDS.indexOf(kind, 1);
    if (k < 0) fail(`unknown kind ${kind}`);
    return check(wasm.send(this.at, a, k, b, c, size, timeout));
  }
  accept(from, transfer) { check(wasm.btm_accept(this.at, ...put(rawId(from)), transfer)); }
  reject(from, transfer) { check(wasm.btm_reject(this.at, ...put(rawId(from)), transfer)); }
  cancel(peer, transfer, outgoing) { check(wasm.btm_cancel(this.at, ...put(rawId(peer)), transfer, outgoing ? 1 : 0)); }
  datagram(to, data, bulk) {
    if (data.length > 440) throw new MeshError(-3);
    check(wasm.btm_datagram(this.at, ...put(rawId(to), data), data.length, bulk ? 1 : 0));
  }
  publish(topic, data, channelKey, urgent) {
    if (data.length > 320) throw new MeshError(-3);
    const [t, d, k] = put(zero(topic), data, ...(channelKey ? [key(channelKey)] : []));
    const passedTo = check(wasm.publish(this.at, t, d, data.length, k ?? 0, urgent ? 1 : 0));
    return { publication: wasm.btm_publication(this.at) >>> 0, passedTo };
  }
  subscribe(pattern) { check(wasm.btm_subscribe(this.at, ...put(zero(pattern)))); }
  unsubscribe(pattern) { check(wasm.btm_unsubscribe(this.at, ...put(zero(pattern)))); }
  join(channelKey) { check(wasm.btm_add_channel(this.at, ...put(key(channelKey)))); }
  leave(channelKey) { check(wasm.btm_remove_channel(this.at, ...put(key(channelKey)))); }
  peers() {
    found = [];
    wasm.peers(this.at);
    return found;
  }
  peer(id) {
    found = [];
    if (isId(id)) wasm.peer_get(this.at, ...put(rawId(id)));
    return found[0];
  }
  neighbors(of) {
    const n = wasm.btm_neighbors(this.at, of ? put(rawId(of))[0] : 0, scratch + 64, 64);
    return Array.from({ length: n }, (_, i) => hexAt(scratch + 64 + i * ID_LEN));
  }
  stats() {
    wasm.stats(this.at, scratch);
    const [received, sent, forwarded, duplicates, dropped, invalid, framesLost, retransmits, handshakes] =
      new Uint32Array(wasm.memory.buffer, scratch, 9);
    return { received, sent, forwarded, duplicates, dropped, invalid, framesLost, retransmits, handshakes };
  }
}

const maxLinks = () => wasm.max_links();

function idFromSeed(seed) {
  const [s, out] = put(seed, new Uint8Array(ID_LEN));
  need().btm_id_from_seed(s, out);
  mem().fill(0, s, s + 32);
  return hexAt(out);
}

/** Whether a subscription covers a topic: `*` stands for one level, `**` for any number. */
const topicMatches = (pattern, topic) => !!need().btm_topic_match(...put(zero(pattern), zero(topic)));

// ---- Finding each other ----

/** Distance in metres and bearing in degrees clockwise from true north. */
function direction(from, to) {
  need().btm_direction(from.latitude, from.longitude, to.latitude, to.longitude, scratch, scratch + 8);
  const [distance, bearing] = new Float64Array(wasm.memory.buffer, scratch, 2);
  return { distance, bearing };
}
/** Very rough distance in metres for a signal strength in dBm. Walls and bodies change it threefold. */
const signalDistance = (rssi) => need().btm_signal_distance(rssi);

function encodePosition({ fix = null, signal = null, stopped = false }) {
  need().position_encode(fix ? 1 : 0, fix?.latitude ?? 0, fix?.longitude ?? 0, fix?.accuracy ?? -1,
    Math.min(65535, Math.max(0, fix?.age ?? 0)), signal == null ? 0 : 1, Math.max(-128, Math.min(127, signal ?? 0)), stopped ? 1 : 0, scratch);
  return mem().slice(scratch, scratch + 15);
}
function decodePosition(data) {
  return data.length <= 440 && need().position_decode(...put(data), data.length) === 0 ? found : null;
}

// ---- Live streams ----

const CODECS = ["control", "opus", "h264", "text"];
const flagsOf = (f) => ({ start: !!(f & 1), end: !!(f & 2), key: !!(f & 4), more: !!(f & 8) });
const flagBits = (p) => (p.start ? 1 : 0) | (p.end ? 2 : 0) | (p.key ? 4 : 0) | (p.more ? 8 : 0);

/** Make one packet of a live stream, to be sent with `datagram` or `publish`. */
function encodeStreamPacket(packet) {
  const data = bytes(packet.data ?? ""), codec = CODECS.includes(packet.codec) ? CODECS.indexOf(packet.codec) : packet.codec;
  if (data.length > 312) throw new MeshError(-3);
  if (!Number.isInteger(codec)) fail(`unknown codec ${codec}`);
  const at = put(data)[0], out = scratch + 512;
  const n = check(need().stream_encode(codec, flagBits(packet), packet.stream, packet.seq, at, data.length, out));
  return mem().slice(out, out + n);
}
/** The packet in a datagram or publication, or null if it is something else. */
function decodeStreamPacket(data) {
  return data.length <= 440 && need().stream_decode(...put(data), data.length) === 0 ? found : null;
}

/** Puts the packets of one stream back in order and absorbs uneven arrival. Push packets as they arrive and
 *  pop one per packet duration. */
class JitterBuffer {
  #at;
  /** depth: packets to collect before playing starts, e.g. 3 for voice packets of 60 ms. */
  constructor(depth = 3) {
    this.#at = alloc(need().jitter_size());
    wasm.btm_jitter_init(this.#at, depth);
  }
  push(packet) {
    const data = bytes(packet.data);
    if (this.#at && data.length <= 312) wasm.jitter_push(this.#at, flagBits(packet), packet.seq, ...put(data), data.length);
  }
  /** The next packet, or "wait" (play silence and ask again), "lost" (conceal it) or "done" (the stream is over). */
  pop() {
    if (!this.#at) return "done";
    const n = wasm.btm_jitter_pop(this.#at, scratch, scratch + 320);
    if (n < 0) return ["wait", "lost", "done"][-1 - n];
    return { data: mem().slice(scratch, scratch + n), ...flagsOf(mem()[scratch + 320]) };
  }
  /** Give its memory back. The buffer cannot be used afterwards. */
  free() {
    if (this.#at) release(this.#at, wasm.jitter_size());
    this.#at = 0;
  }
}

// A place is an ordinary text message that consists of nothing but a geo: URI (RFC 5870), see docs/APP.md.

const LABEL_MAX = 60;

/** { latitude, longitude, accuracy, label } or null, which means: show the message as plain text. */
function parsePlace(text) {
  const m = /^geo:(-?\d{1,3}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)(?:,-?\d+(?:\.\d+)?)?((?:;[\w-]+(?:=[^;\s]*)?)*)$/i.exec(text ?? "");
  if (!m) return null;
  const latitude = Number(m[1]), longitude = Number(m[2]);
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return null;
  const more = new Map(m[3].split(";").slice(1).map((p) => [p.split("=", 1)[0].toLowerCase(), p.slice(p.indexOf("=") + 1)]));
  if ((more.get("crs") ?? "wgs84").toLowerCase() !== "wgs84") return null; // these numbers mean something else
  if (!/^(\d+(\.\d+)?)?$/.test(more.get("u") ?? "")) return null;
  try {
    const label = decodeURIComponent(more.get("label") ?? "").replace(/\p{Cc}/gu, " ");
    if (encoder.encode(label).length > LABEL_MAX) return null;
    return { latitude, longitude, accuracy: more.get("u") ? Number(more.get("u")) : null, label };
  } catch {
    return null; // not UTF-8
  }
}

/** The text to send for a place. `accuracy` in metres and `label` are optional; a long label is cut to 60 bytes. */
function formatPlace({ latitude, longitude, accuracy, label }) {
  if (!(Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180)) throw new RangeError("not a place on Earth");
  const number = (x) => (Number(x.toFixed(6)) || 0).toFixed(6).replace(/0$/, ""); // 5 or 6 decimals, never -0
  const b = encoder.encode(label ?? "");
  let n = Math.min(b.length, LABEL_MAX);
  while (n < b.length && (b[n] & 0xc0) === 0x80) n--; // not through the middle of a character
  return `geo:${number(latitude)},${number(longitude)}` + (accuracy >= 0 ? `;u=${Math.round(accuracy)}` : "") +
    (n ? `;label=${encodeURIComponent(decode(b.subarray(0, n)))}` : "");
}

/** The result of a promise, or a TimeoutError if it takes too long. Browsers leave some promises open for ever. */
const within = (ms, promise) => {
  let timer;
  const late = new Promise((_, no) => (timer = setTimeout(() => no(new DOMException("no answer", "TimeoutError")), ms)));
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
};

// Message bodies that are too big to pass around as one array.

const BLOCK = 64 * 1024, AHEAD = 4;
const WINDOW = 2 * 64 * 440; // the core reads at most this far beyond the last confirmed byte
const IN_MEMORY = 4 * 1024 * 1024; // larger incoming files go to the browser's private file system
const DAY = 24 * 3600 * 1000;

/** Outgoing bytes that are in memory already. */
class MemorySource {
  ready = true;
  confirmed = 0;
  #data;
  constructor(data) {
    this.#data = new Uint8Array(data); // Buffer.slice() shares storage with its caller
  }
  read(offset, out) {
    if (offset + out.length > this.#data.length) return false;
    out.set(this.#data.subarray(offset, offset + out.length));
    return true;
  }
}

/** Outgoing Blob or File. The core wants them at once but a Blob only hands them out later, so this keeps the part
 *  that can be asked for next in memory and tells the messenger to hold still while that part is missing. */
class BlobSource {
  #blob;
  #blocks = new Map();
  #confirmed = 0;
  #loaded;
  constructor(blob, loaded) {
    this.#blob = blob;
    this.#loaded = loaded;
    this.#load();
  }
  /** The recipient has everything before this offset. It can go back to 0 if the recipient restarted. */
  set confirmed(offset) {
    this.#confirmed = offset;
    this.#load();
  }
  get ready() {
    const end = Math.min(this.#blob.size, this.#confirmed + WINDOW);
    for (let i = Math.floor(this.#confirmed / BLOCK); i * BLOCK < end; i++) if (!this.#blocks.get(i)) return false;
    return true;
  }
  /** Copy to `out`; false if the bytes cannot be read. */
  read(offset, out) {
    for (let done = 0; done < out.length; ) {
      const at = offset + done, block = this.#blocks.get(Math.floor(at / BLOCK));
      if (!block?.length) return false;
      const part = block.subarray(at % BLOCK, (at % BLOCK) + out.length - done);
      out.set(part, done);
      done += part.length;
    }
    return true;
  }
  #load() {
    const first = Math.floor(this.#confirmed / BLOCK);
    for (const i of this.#blocks.keys()) if (i && (i < first || i >= first + AHEAD)) this.#blocks.delete(i);
    for (let i = first; i < first + AHEAD && i * BLOCK < this.#blob.size; i++) if (!this.#blocks.has(i)) this.#fetch(i);
  }
  async #fetch(i) {
    this.#blocks.set(i, null);
    let data = new Uint8Array(); // stays empty if the file is gone, has changed or does not answer: the transfer fails
    try {
      data = new Uint8Array(await within(10_000, this.#blob.slice(i * BLOCK, (i + 1) * BLOCK).arrayBuffer()));
    } catch {}
    if (this.#blocks.get(i) === null) this.#blocks.set(i, data);
    this.#loaded();
  }
}

/** Incoming bytes, in any order. Nothing is reserved for a size that the sender only claims.
 *
 *  The sender is told "delivered" as soon as we have taken the last part, but the disk answers later. So when only one
 *  part is missing, the file is finished without it, and `ready` is false until that is done: the messenger waits. The
 *  last part stays in memory. If the disk is full, taking the next part throws, and the sender gets to know. */
class Sink {
  got = 0;
  ready = true;
  #size;
  #part = 0; // the length of every part but the last
  #blocks = new Map(); // what is not in the file
  #file; // a promise; null inside means that everything stays in memory
  #written = Promise.resolve();
  #done; // the finished file
  #error;
  #settled;
  constructor(size, settled) {
    this.#size = size;
    this.#settled = settled;
    if (size > IN_MEMORY) this.#file = privateFile().catch(() => null);
  }
  write(offset, data) {
    if (this.#error) throw this.#error;
    for (let done = 0; done < data.length; ) {
      const at = offset + done, i = Math.floor(at / BLOCK), part = data.subarray(done, done + BLOCK - (at % BLOCK));
      let b = this.#blocks.get(i);
      if (!b) this.#blocks.set(i, (b = { bytes: new Uint8Array(Math.min(BLOCK, this.#size - i * BLOCK)), got: 0 }));
      b.bytes.set(part, at % BLOCK);
      b.got += part.length;
      done += part.length;
      if (this.#file && !this.#done && b.got === b.bytes.length) this.#store(i, b.bytes);
    }
    this.got += data.length;
    this.#part = Math.max(this.#part, data.length);
    const missing = this.#size - this.got;
    if (this.#file && missing && missing <= this.#part) this.#finish();
  }
  #store(i, data) {
    this.#written = this.#written.then(async () => {
      const file = await this.#file;
      if (!file) return;
      await file.out.write({ type: "write", position: i * BLOCK, data });
      this.#blocks.delete(i);
    });
    this.#written.catch((e) => (this.#error = e));
  }
  async #finish() {
    this.ready = false;
    try {
      await within(10_000, this.#written);
      const file = await this.#file;
      if (file) await within(10_000, file.out.close());
      this.#done = (await file?.handle.getFile()) ?? new Blob();
    } catch (e) {
      this.#error = e;
    }
    this.ready = true;
    this.#settled();
  }
  bytes() {
    const out = new Uint8Array(this.#size);
    for (const [i, b] of this.#blocks) out.set(b.bytes, i * BLOCK);
    return out;
  }
  /** Everything received as a Blob of this type. */
  blob(type) {
    const parts = [];
    let end = 0;
    for (const i of [...this.#blocks.keys()].sort((a, b) => a - b)) {
      if (i * BLOCK > end) parts.push(this.#done.slice(end, i * BLOCK));
      parts.push(this.#blocks.get(i).bytes);
      end = (i + 1) * BLOCK;
    }
    if (end < this.#size) parts.push(this.#done.slice(end, this.#size));
    return new Blob(parts, { type });
  }
  discard() {
    this.#blocks.clear();
    this.#file?.then((f) => f?.remove()).catch(() => {});
  }
}

/** A new file in the browser's private file system (OPFS). Files older than a day are removed first, because
 *  nothing tells us when a page is done with them. */
async function privateFile() {
  const root = await navigator.storage.getDirectory();
  const dir = await root.getDirectoryHandle("bluetooth-messaging", { create: true });
  for await (const [name, old] of dir.entries()) {
    try {
      if (Date.now() - (await old.getFile()).lastModified > DAY) await dir.removeEntry(name);
    } catch {} // in use by another tab
  }
  const name = crypto.randomUUID(), handle = await dir.getFileHandle(name, { create: true }), out = await handle.createWritable();
  return {
    handle, out,
    async remove() {
      await out.abort().catch(() => {});
      await dir.removeEntry(name);
    },
  };
}

/** The type for a received Blob. Text, HTML and SVG get none: a blob: address belongs to the page's own origin, so
 *  opening a stranger's HTML there would run their script with access to the identity. */
const safeType = (mime) =>
  /^(image\/(jpeg|png|gif|webp|avif|heic|heif|bmp)|(audio|video)\/[\w.+-]+)$/i.test(mime) ? mime : "application/octet-stream";

const unwrap = (request) => new Promise((ok, no) => {
  request.onsuccess = () => ok(request.result);
  request.onerror = () => no(request.error);
});

/** The private identity of this device: 32 random bytes from which all keys are derived. Whoever has them can
 *  act as this person, so they do not show up when an Identity is printed. */
class Identity {
  #seed;
  constructor(seed) {
    if (!(seed instanceof Uint8Array) || seed.length !== 32) throw new TypeError("a seed is a Uint8Array of 32 bytes");
    this.#seed = seed.slice();
    this.id = idFromSeed(this.#seed);
  }
  /** A copy of the secret, for keeping it somewhere else. */
  get seed() { return this.#seed.slice(); }

  static async create() {
    await load();
    return new Identity(crypto.getRandomValues(new Uint8Array(32)));
  }
  static async fromSeed(seed) {
    await load();
    return new Identity(seed);
  }
  /** The identity kept in this browser's IndexedDB, made on first use. It is not encrypted there: see the README
   *  for what that means. */
  static async load(name = "default") {
    if (!globalThis.indexedDB) {
      throw new Error("there is no IndexedDB here: keep identity.seed yourself and use Identity.fromSeed(seed)");
    }
    const fresh = await Identity.create();
    const open = indexedDB.open("bluetooth-messaging", 1);
    open.onupgradeneeded = () => open.result.createObjectStore("identity");
    const db = await unwrap(open);
    try {
      // Reading and writing in one transaction, so that two tabs opened together agree on one identity.
      const change = db.transaction("identity", "readwrite"), store = change.objectStore("identity");
      const saved = new Promise((ok, no) => {
        change.oncomplete = ok;
        change.onabort = () => no(change.error);
      });
      const seed = await unwrap(store.get(name));
      if (seed) return new Identity(seed);
      store.add(fresh.#seed, name);
      await saved; // an identity that is gone after the next visit must not look like a good one
      return fresh;
    } finally {
      db.close();
    }
  }
}

const SERVICE = "deea7eb2-d4b1-4386-bfd9-ff5f948ebb5b";
const RX = "d69cb6c8-0f90-4021-8ccb-ffe38e88db42"; // we write
const TX = "7081a1ba-c1a4-4695-9877-924f7222f23b"; // the phone notifies
const BURST = 8;
const PATIENCE = 10_000; // a browser can leave a promise open for ever when a connection dies without Bluetooth noticing

/** Connects this page to nearby phones and computers. Browsers can only open connections, not accept them, and only
 *  to devices that a person picks in the browser's own list; from there the mesh reaches everyone else. */
class WebBluetoothTransport extends EventTarget {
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

const PEER_UP = 1, PEER_UPDATE = 2, PEER_DOWN = 3, SESSION = 4, MESSAGE = 5, OFFER = 6, CHUNK = 7, RECEIVED = 8, PROGRESS = 9,
  DELIVERED = 10, FAILED = 11, PUBLISH = 12, DATAGRAM = 13, LINK_PEER = 14, LINK_CLOSE = 15, LINK_VERSION = 16, PASSED = 17;
const OUR_VERSION = 2; // of the wire format
const isSmall = (kind, size) => (kind === "text" || kind === "data") && size <= 4 * 1024 * 1024;

/** A message did not arrive. `reason` says why. */
class TransferFailed extends Error {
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
class Messenger extends EventTarget {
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

/** Connects messengers inside one program: for tests, demos and browsers without Bluetooth. A connection can be
 *  made slow and lossy like a real one. */
class LoopbackTransport {
  #host;
  #ends = new Map(); // link -> this side of a connection
  constructor({ mtu = 185 } = {}) {
    this.mtu = mtu;
  }
  start(host) {
    this.#host = host;
    host.bluetooth("on");
  }
  stop() {
    for (const e of this.#ends.values()) e.disconnect();
    this.#host = undefined;
  }
  /** Join two started transports, as if their devices came into range. Returns an object to separate them again.
   *  latency: milliseconds; rate: bytes per second; loss: share of lost frames, 0 to 1;
   *  onframe(from, to, bytes, lost): called with the two transports for every frame that is sent. */
  static connect(a, b, { latency = 0, rate = Infinity, loss = 0, onframe } = {}) {
    if (!a.#host || !b.#host) throw new Error("start both messengers before connecting their transports");
    const ends = [[a, b], [b, a]].map(([me, far], i) => ({ me, far, link: me.#host.linkUp({ initiator: !i, mtu: me.mtu }), busy: false }));
    if (ends.some((e) => e.link === null)) {
      for (const e of ends) if (e.link !== null) e.me.#host.linkDown(e.link);
      throw new Error("no more connections possible");
    }
    let open = true;
    const disconnect = () => {
      if (!open) return;
      open = false;
      for (const e of ends) {
        e.me.#ends.delete(e.link);
        e.me.#host?.linkDown(e.link);
      }
    };
    ends.forEach((e, i) => {
      const other = ends[1 - i];
      e.disconnect = disconnect;
      e.flush = () => {
        if (e.busy || !open) return;
        const batch = [];
        let size = 0;
        while (batch.length < (rate === Infinity ? 64 : 1)) {
          const f = e.me.#host.nextFrame(e.link);
          if (!f) break;
          batch.push(f);
          size += f.length;
        }
        if (!batch.length) return;
        e.busy = true;
        setTimeout(() => {
          e.busy = false;
          if (!open) return;
          const arrived = batch.filter((f) => {
            const lost = Math.random() < loss;
            onframe?.(e.me, e.far, f.length, lost);
            return !lost;
          });
          const deliver = () => { if (open) for (const f of arrived) e.far.#host?.received(other.link, f); };
          latency ? setTimeout(deliver, latency) : deliver();
          e.flush();
        }, (size / rate) * 1000);
      };
      e.me.#ends.set(e.link, e);
    });
    return { disconnect };
  }
  flush(link) { this.#ends.get(link)?.flush(); }
  close(link) { this.#ends.get(link)?.disconnect(); }
  identified() {}
}

/** Three simulated devices nearby, to try things without Bluetooth: Ada next to us, Ben behind her and a sensor
 *  behind him. They use the real library; only the radio is replaced, at the speed we measured with phones. */
class SimulatedTransport extends LoopbackTransport {
  #others = [];
  #timers = [];
  async start(host) {
    super.start(host);
    const radio = { latency: 30, rate: 15_000 };
    let last = this;
    for (const [name, sensor] of [["Ada", false], ["Ben", false], ["Kitchen sensor", true]]) {
      const transport = new LoopbackTransport();
      const m = await Messenger.start({ name, transport, sensor, identity: await Identity.create() });
      this.#others.push(m);
      try {
        LoopbackTransport.connect(last, transport, radio);
      } catch {
        return this.stop(); // stopped while we were starting
      }
      last = transport;
    }
    const [ada, ben, sensor] = this.#others;
    for (const m of [ada, ben]) {
      m.addEventListener("message", ({ detail: e }) => this.#later(600, () =>
        m.send(e.from, e.text ? `This is ${m.name}. You wrote: ${e.text}` : `This is ${m.name}. Your ${e.kind} arrived: ${e.size} bytes.`).catch(() => {})));
    }
    ada.addEventListener("message", ({ detail: e }) => this.#later(1500, () =>
      ada.send(e.from, formatPlace({ latitude: 41.00824, longitude: 28.97836, label: "Meeting point" })).catch(() => {})));
    ben.subscribe("chat/public");
    ben.addEventListener("published", ({ detail: e }) => this.#later(900, () => ben.publish("chat/public", `Hello ${e.name || "there"}, I can read this too.`)));
    let degrees = 21;
    this.#timers.push(setInterval(() => {
      degrees = Math.round((degrees + (Math.random() - 0.5) / 2) * 10) / 10;
      sensor.publish("sensors/kitchen/temperature", degrees.toFixed(1));
    }, 4000));
  }
  async stop() {
    super.stop();
    this.#timers.splice(0).forEach(clearInterval);
    await Promise.all(this.#others.splice(0).map((m) => m.close()));
  }
  #later(ms, act) { this.#timers.push(setTimeout(() => this.#others.length && act(), ms)); }
}

const CORE = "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";

return { load, MeshError, topicMatches, direction, signalDistance, encodePosition, decodePosition, encodeStreamPacket, decodeStreamPacket, JitterBuffer, parsePlace, formatPlace, Identity, WebBluetoothTransport, Messenger, TransferFailed, LoopbackTransport, SimulatedTransport };
})();
