// A small model of the library's routing (core/src/btm.c), so that the map on this page behaves like the
// real thing: announcements flood the network, each device remembers from whom it got the first copy, and
// messages follow that trail back. Where no trail is known, a device passes the message to everyone in range.
// Simplified: no encryption, no radio losses, and time runs slower.

export const MAX_STEPS = 30 // the library's default, see btm_config.ttl
const ANNOUNCE = 7000 // 30 s in the library
const NOTICE = 700 // until a broken connection is noticed
const CONNECT = 500
const SPEED = { announce: 300, message: 640, confirm: 430 } // one step, in ms

export class Mesh {
  constructor(range) {
    this.range = range
    this.t = 0
    this.nodes = new Map()
    this.links = new Map() // "A|B" -> { a, b, at, up, lost }
    this.air = [] // packets on their way between two devices
    this.seed = 11
    this.count = 0
    this.onDelivered = () => {}
  }
  random() { return (this.seed = (this.seed * 1103515245 + 12345) % 2147483648) / 2147483648 }

  add(name, x, y, machine = false) {
    this.nodes.set(name, {
      name, x, y, machine, on: true, routes: new Map(), seen: new Set(), last: -9999,
      announceAt: this.t + this.random() * 1000,
    })
  }
  get(name) { return this.nodes.get(name) }
  link(a, b) { return this.links.get(a < b ? a + '|' + b : b + '|' + a) }
  connected(a, b) { const l = this.link(a, b); return !!l && l.up && !l.lost }
  neighbours(name) { return [...this.nodes.keys()].filter(o => o !== name && this.connected(name, o)) }

  /** Fewest steps between two devices, whatever the limit; 0 if there is no chain at all. */
  distance(from, to) {
    const steps = new Map([[from, 0]]), queue = [from]
    for (const n of queue) for (const o of this.neighbours(n)) if (!steps.has(o)) { steps.set(o, steps.get(n) + 1); queue.push(o) }
    return steps.get(to) ?? 0
  }

  // ---- Sending ----
  transmit(from, to, packet) {
    this.air.push({ from, to, packet, start: this.t, time: SPEED[packet.kind] * (.85 + this.random() * .3) })
  }
  flood(from, packet, except) { for (const o of this.neighbours(from)) if (o !== except) this.transmit(from, o, packet) }
  forward(from, packet, except) {
    const via = this.connected(from, packet.to) ? packet.to : this.get(from).routes.get(packet.to)
    if (via && via !== except && this.connected(from, via)) this.transmit(from, via, packet)
    else this.flood(from, packet, except)
  }
  packet(kind, from, to, more) { return { id: ++this.count, kind, from, to, left: MAX_STEPS, path: [from], ...more } }
  send(from, to, ref) { this.forward(from, this.packet('message', from, to, { ref })) }

  announceSoon(n) {
    const at = Math.max(this.t + 200 + this.random() * 800, n.last + 3000)
    if (at < n.announceAt) n.announceAt = at
  }

  arrive({ from, to, packet }) {
    const n = this.get(to)
    if (!n.on || !this.connected(from, to) || packet.from === to || n.seen.has(packet.id)) return
    n.seen.add(packet.id)
    if (packet.kind === 'announce') {
      if (!n.routes.has(packet.from)) this.announceSoon(n) // somebody new: introduce ourselves too
      n.routes.set(packet.from, from)
    } else if (packet.to === to) {
      if (packet.kind === 'message') {
        this.onDelivered('message', packet)
        this.forward(to, this.packet('confirm', to, packet.from, { ref: packet.ref }))
      } else this.onDelivered('confirm', packet)
      return
    }
    if (packet.left <= 1) return
    const next = { ...packet, left: packet.left - 1, path: [...packet.path, to] }
    if (packet.kind === 'announce') this.flood(to, next, from)
    else this.forward(to, next, from)
  }

  // ---- Time ----
  step(ms) {
    this.t += ms
    this.updateLinks()
    for (const n of this.nodes.values()) {
      if (!n.on || this.t < n.announceAt) continue
      n.last = this.t
      n.announceAt = this.t + ANNOUNCE * (.875 + this.random() / 4)
      this.flood(n.name, this.packet('announce', n.name))
    }
    const due = this.air.filter(h => this.t >= h.start + h.time)
    this.air = this.air.filter(h => this.t < h.start + h.time && this.get(h.from).on && this.connected(h.from, h.to))
    due.forEach(h => this.arrive(h))
  }
  updateLinks() {
    const all = [...this.nodes.values()]
    for (let i = 0; i < all.length; i++) for (let j = i + 1; j < all.length; j++) {
      const [a, b] = all[i].name < all[j].name ? [all[i], all[j]] : [all[j], all[i]]
      const key = a.name + '|' + b.name, l = this.links.get(key)
      const near = a.on && b.on && Math.hypot(a.x - b.x, a.y - b.y) < this.range * (l ? 1.04 : 1)
      if (near && !l) this.links.set(key, { a: a.name, b: b.name, at: this.t, up: false, lost: 0 })
      else if (near && l.lost) l.lost = 0
      else if (near && !l.up && this.t > l.at + CONNECT) {
        l.up = true
        for (const [n, o] of [[a, b], [b, a]]) { this.transmit(n.name, o.name, this.packet('announce', n.name)); this.announceSoon(n) }
      } else if (!near && l && !l.lost) l.lost = this.t
      else if (!near && l && (!l.up || this.t > l.lost + NOTICE)) {
        this.links.delete(key)
        for (const [n, o] of [[a, b], [b, a]]) {
          if (!n.on) continue
          for (const [dst, via] of n.routes) if (via === o.name) n.routes.delete(dst)
          this.announceSoon(n)
        }
      }
    }
  }
  toggle(name) {
    const n = this.get(name)
    n.on = !n.on
    n.routes.clear()
    n.announceAt = this.t + 1000
  }
}
