// Message bodies that are too big to pass around as one array.
import { within } from "./within.js";

const BLOCK = 64 * 1024, AHEAD = 4;
const WINDOW = 2 * 64 * 440; // the core reads at most this far beyond the last confirmed byte
const IN_MEMORY = 4 * 1024 * 1024; // larger incoming files go to the browser's private file system
const DAY = 24 * 3600 * 1000;

/** Outgoing bytes that are in memory already. */
export class MemorySource {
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
export class BlobSource {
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
export class Sink {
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
export const safeType = (mime) =>
  /^(image\/(jpeg|png|gif|webp|avif|heic|heif|bmp)|(audio|video)\/[\w.+-]+)$/i.test(mime) ? mime : "application/octet-stream";
