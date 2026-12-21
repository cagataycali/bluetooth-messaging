// The C core as WebAssembly. One instance serves every Messenger in the program.

const decoder = new TextDecoder();
export const encoder = new TextEncoder();
export const decode = (data) => decoder.decode(data);
const KINDS = ["data", "text", "image", "video", "audio", "file", "data"];
const REASONS = ["none", "rejected", "cancelled", "timeout", "peerRestarted", "busy", "unreadable"];
const ERRORS = {
  [-1]: "invalid argument", [-2]: "too much at once, try again shortly", [-3]: "too big", [-4]: "not found",
  [-5]: "encryption is being set up, try again shortly",
};
const FRAME_MAX = 512, ID_LEN = 16;

/** The core refused something. `code` is the btm_result. */
export class MeshError extends Error {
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
export function load(source) {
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
export const bytes = (data) =>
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

export const peerInfo = (id, name, caps, hops, secure) =>
  ({ id, name, hops, secure, relay: !!(caps & 1), media: !!(caps & 2), sensor: !!(caps & 4) });

/** Thin wrapper around one btm_node. `event` and `read` are called from inside the core: they must not throw, and only
 *  `event` may call back, with `reject` or `cancel`. */
export class Node {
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

export const maxLinks = () => wasm.max_links();

export function idFromSeed(seed) {
  const [s, out] = put(seed, new Uint8Array(ID_LEN));
  need().btm_id_from_seed(s, out);
  mem().fill(0, s, s + 32);
  return hexAt(out);
}

/** Whether a subscription covers a topic: `*` stands for one level, `**` for any number. */
export const topicMatches = (pattern, topic) => !!need().btm_topic_match(...put(zero(pattern), zero(topic)));

// ---- Finding each other ----

/** Distance in metres and bearing in degrees clockwise from true north. */
export function direction(from, to) {
  need().btm_direction(from.latitude, from.longitude, to.latitude, to.longitude, scratch, scratch + 8);
  const [distance, bearing] = new Float64Array(wasm.memory.buffer, scratch, 2);
  return { distance, bearing };
}
/** Very rough distance in metres for a signal strength in dBm. Walls and bodies change it threefold. */
export const signalDistance = (rssi) => need().btm_signal_distance(rssi);

export function encodePosition({ fix = null, signal = null, stopped = false }) {
  need().position_encode(fix ? 1 : 0, fix?.latitude ?? 0, fix?.longitude ?? 0, fix?.accuracy ?? -1,
    Math.min(65535, Math.max(0, fix?.age ?? 0)), signal == null ? 0 : 1, Math.max(-128, Math.min(127, signal ?? 0)), stopped ? 1 : 0, scratch);
  return mem().slice(scratch, scratch + 15);
}
export function decodePosition(data) {
  return data.length <= 440 && need().position_decode(...put(data), data.length) === 0 ? found : null;
}

// ---- Live streams ----

const CODECS = ["control", "opus", "h264", "text"];
const flagsOf = (f) => ({ start: !!(f & 1), end: !!(f & 2), key: !!(f & 4), more: !!(f & 8) });
const flagBits = (p) => (p.start ? 1 : 0) | (p.end ? 2 : 0) | (p.key ? 4 : 0) | (p.more ? 8 : 0);

/** Make one packet of a live stream, to be sent with `datagram` or `publish`. */
export function encodeStreamPacket(packet) {
  const data = bytes(packet.data ?? ""), codec = CODECS.includes(packet.codec) ? CODECS.indexOf(packet.codec) : packet.codec;
  if (data.length > 312) throw new MeshError(-3);
  if (!Number.isInteger(codec)) fail(`unknown codec ${codec}`);
  const at = put(data)[0], out = scratch + 512;
  const n = check(need().stream_encode(codec, flagBits(packet), packet.stream, packet.seq, at, data.length, out));
  return mem().slice(out, out + n);
}
/** The packet in a datagram or publication, or null if it is something else. */
export function decodeStreamPacket(data) {
  return data.length <= 440 && need().stream_decode(...put(data), data.length) === 0 ? found : null;
}

/** Puts the packets of one stream back in order and absorbs uneven arrival. Push packets as they arrive and
 *  pop one per packet duration. */
export class JitterBuffer {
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
