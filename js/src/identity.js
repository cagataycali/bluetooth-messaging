import { idFromSeed, load } from "./core.js";

const unwrap = (request) => new Promise((ok, no) => {
  request.onsuccess = () => ok(request.result);
  request.onerror = () => no(request.error);
});

/** The private identity of this device: 32 random bytes from which all keys are derived. Whoever has them can
 *  act as this person, so they do not show up when an Identity is printed. */
export class Identity {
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
