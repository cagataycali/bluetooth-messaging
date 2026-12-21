/** Connects messengers inside one program: for tests, demos and browsers without Bluetooth. A connection can be
 *  made slow and lossy like a real one. */
export class LoopbackTransport {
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
