// The interactive town map: a live run of the model in mesh.js that visitors can disturb, in a town without power.
import { Pen, reduced, onScreen, bubble, tick, clamp, ease } from './draw.js'
import { Mesh, MAX_STEPS } from './mesh.js'
import { createCamera, createNight } from './night.js'

// Positions for three screen shapes, in units that are scaled to the width of the map. "demo" is the device
// whose battery runs out when nobody touches anything. towns, river and camera: see night.js.
const LAYOUTS = [
  { from: 1100, w: 1200, h: 640, max: 1560, range: 178, demo: 'Dana', at: {
    Ada: [110, 528], Ben: [272, 565], Leo: [258, 438], Cem: [420, 490], Dana: [578, 420], Fay: [565, 575], Eli: [735, 350],
    Gus: [725, 525], Sensor: [870, 430], Ivo: [885, 258], Kim: [1032, 400], Hana: [1052, 225] },
    unit: 1, camera: { eye: [.1, 4.7, 10.9], at: [.05, 0, -.4], fov: 62, shift: -.36 },
    towns: [[-4.1, 1.5, .12, 12, 8], [-1.5, 1.1, -.18, 8, 10], [1.9, 1.2, .22, 9, 8], [3.9, .1, -.1, 11, 9], [5.6, 1.9, .3, 8, 6], [-2, -1.5, .3, 10, 5], [1.9, -2.1, .05, 10, 5], [5.8, -2.6, .2, 8, 5], [-5.9, -.6, -.2, 8, 6], [-5.2, -3.4, .1, 8, 4], [3.2, -4.2, .15, 9, 3], [-7.4, 1.6, .2, 6, 7], [7.8, .2, -.2, 6, 7]] },
  { from: 600, w: 740, h: 440, max: 1100, range: 125, demo: 'Dana', at: {
    Ada: [60, 370], Ben: [165, 395], Leo: [150, 285], Cem: [262, 330], Dana: [350, 250], Fay: [375, 375], Eli: [455, 190],
    Gus: [480, 310], Sensor: [565, 235], Ivo: [555, 125], Kim: [680, 215], Hana: [670, 100] },
    unit: .7, camera: { eye: [.1, 3.9, 7.6], at: [.05, 0, -.3], fov: 56, shift: -.34 },
    towns: [[-3.6, 1.4, .12, 12, 8], [-1.2, 1.4, -.18, 7, 9], [2, 1.2, .22, 9, 8], [3.9, -.2, -.1, 9, 9], [-1.6, -1.6, .3, 9, 5], [2, -2.4, .05, 9, 5], [5, 2.2, .3, 7, 6], [-5, -.8, -.2, 7, 6], [5.6, -2.8, .2, 7, 5]] },
  { from: 0, w: 390, h: 440, max: 600, range: 100, demo: 'Leo', at: {
    Ada: [48, 385], Ben: [140, 355], Leo: [112, 262], Cem: [205, 285], Dana: [165, 180], Fay: [290, 240], Eli: [240, 122],
    Gus: [330, 152], Hana: [312, 62] },
    unit: .56, camera: { eye: [.03, 7.4, 6.1], at: [0, 0, -.05], fov: 29.5, shift: -.36 },
    towns: [[-2.5, 2, .12, 8, 8], [-.5, 2.5, -.18, 7, 6], [1.9, 1.6, .22, 8, 8], [-2, -.7, -.1, 7, 8], [2.7, -1.3, .1, 8, 8], [.1, -2.6, .3, 8, 6], [-.2, .7, .2, 5, 6], [-2.6, -3.4, .1, 7, 5], [3, -4, .2, 7, 4]] },
]
const TEAL = [.30, .86, .84], FIRE = [1, .72, .28]
/** The opening: the town has light, the power fails from west to east, and then only the phones glow. In ms. */
const CUT = { flicker: 1300, from: 1650, to: 3500, phones: 2900, end: 4700 }
const FROM = 'Ada', TO = 'Hana'
const TEXTS = ['Meet by the stage?', 'I’m at the gate', 'Are you all right?', 'Meet at the bridge']

const list = names => names.length < 2 ? names.join('') : names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1]

export function startMap(root) {
  const box = root.querySelector('.map'), status = root.querySelector('.status'), live = root.querySelector('.live')
  const [sendButton, pauseButton, resetButton] = ['send', 'pause', 'reset'].map(n => root.querySelector(`[data-do=${n}]`))
  const svg = box.querySelector('svg.net')
  svg.removeAttribute('viewBox')
  svg.setAttribute('role', 'group') // the devices inside become controls
  svg.setAttribute('aria-label', 'Map with devices')
  const pen = new Pen(svg, ['range', 'links', 'trail', 'dots', 'nodes', 'top', 'hit'])
  const canvas = document.createElement('canvas')
  canvas.setAttribute('aria-hidden', 'true')
  let night = createNight(canvas) // null: no WebGL 2, then everything is drawn flat into the SVG
  let eye = night ?? createCamera()
  box.classList.toggle('flat', !night)
  if (night) {
    box.querySelector('svg.net').before(canvas)
    // A phone may reclaim the GPU context as the page goes into the background.
    // Keep the current mesh and any chats on the page, and continue with SVG.
    canvas.addEventListener('webglcontextlost', () => {
      night = null
      canvas.remove()
      box.classList.add('flat')
      eye = createCamera()
      eye.size(width, height)
      frame()
      opening = CUT.end
      draw()
    }, { once: true })
  }

  let layout, mesh, width = 0, height = 0, opening = 0, clock = 0
  let mail, sent, story, note, speakNext = false, playing = !reduced.matches, active = null
  const hits = new Map()
  const world = n => { // where a device stands in the town; the model itself is flat
    const x = (n.x - layout.w / 2) / 100, z = (n.y - layout.h / 2) / 100
    return [x, (night ? night.ground(x, z) : 0) + .05 * layout.unit, z]
  }
  const place = n => eye.project(...world(n))
  const X = n => place(n).x, Y = n => place(n).y
  const sway = { x: 0, y: 0, toX: 0, toY: 0 }

  // ---- Messages from Ada to Hana ----
  function write() {
    mail = { ref: ++sent, text: TEXTS[(sent - 1) % TEXTS.length], born: mesh.t, left: 0, next: mesh.t + (playing ? 1300 : 0), tries: 0, path: null, arrived: 0, confirmed: 0 }
  }
  function deliver(kind, packet) {
    if (packet.ref !== mail.ref) return
    if (kind === 'confirm') mail.confirmed ||= mesh.t
    else if (!mail.arrived) {
      mail.arrived = mesh.t
      mail.path = [...packet.path, TO]
      tell()
      if (speakNext) { live.textContent = status.textContent; speakNext = false }
    }
  }
  function work() {
    const a = mesh.get(FROM)
    if (!mail.confirmed && mesh.t >= mail.next) {
      if (a.on && a.routes.has(TO)) { // known: send, and again if no confirmation comes back
        mesh.send(FROM, TO, mail.ref)
        mail.left ||= mesh.t
        mail.next = mesh.t + 4600
        mail.tries++
      } else mail.next = mesh.t + 250
    }
    if (mail.confirmed && mesh.t > mail.confirmed + 2600) {
      if (story !== null) { // nobody is touching the map: let one battery run out and come back
        story = (story + 1) % 4
        if (story === 1 || story === 3) mesh.toggle(layout.demo)
        note = story === 1 ? `${layout.demo}’s battery is empty. ` : story === 3 ? `${layout.demo} is back. ` : ''
      } else note = ''
      write()
    }
  }

  function tell() {
    const a = mesh.get(FROM), b = mesh.get(TO), steps = mesh.distance(FROM, TO)
    let s
    if (mail.path) {
      const relays = mail.path.slice(1, -1)
      s = relays.length
        ? `${list(relays)} passed the message on. ${relays.length > 1 ? 'None of them' : relays[0]} can ${relays.length > 1 ? '' : 'not '}read it.`
        : 'Ada and Hana are in range of each other, so the message went directly.'
    } else if (!a.on) s = 'Ada’s own phone is off, so nothing can be sent.'
    else if (!b.on) s = 'Hana’s phone is off. Ada’s phone keeps the message and tries again.'
    else if (!steps) s = 'No chain of devices leads to Hana now. Ada’s phone keeps the message and tries again.'
    else if (steps > MAX_STEPS) s = `The shortest chain to Hana has ${steps} steps, and messages stop after ${MAX_STEPS}. Ada’s phone keeps the message and tries again.`
    else s = 'Ada writes to Hana, who is far outside Ada’s own range.'
    s = note + s
    if (status.textContent !== s) status.textContent = s
  }

  // ---- Drawing ----
  const awake = i => ease(opening, CUT.phones + i * 110, CUT.phones + 500 + i * 110)
  function draw() {
    const t = mesh.t, all = [...mesh.nodes.values()]
    eye.look(night ? [sway.x + Math.sin(clock / 5200) * .1, sway.y + Math.sin(clock / 7100) * .05] : [0, 0])
    pen.begin()
    ;(night ? scenery : flat)(t, all)
    all.forEach((n, i) => {
      const { x, y } = place(n), main = n.name === FROM || n.name === TO
      pen.put('nodes', 'n' + n.name, 'text', { class: 'name' + (n.on ? '' : ' dim') + (main ? ' main' : ''), x, y: y + 24, opacity: awake(i) }, n.on ? n.name : n.name + ', off')
    })
    if (opening >= CUT.end) {
      const a = mesh.get(FROM), b = mesh.get(TO)
      if (playing && !mail.confirmed) say('say', a, mail.text, ease(t, mail.born, mail.born + 250) * (mail.left ? 1 - ease(t, mail.left + 250, mail.left + 700) : 1)) // it turns into the light
      if (mail.arrived) say('got', b, mail.text, playing ? ease(t, mail.arrived, mail.arrived + 250) * (1 - ease(t, mail.arrived + 3200, mail.arrived + 3900)) : 1)
      if (mail.confirmed) tick(pen, 'ok', X(a) + 17, Y(a) - 12, playing ? ease(t, mail.confirmed, mail.confirmed + 200) : 1)
    }
    pen.end()
    for (const [name, g] of hits) { const { x, y } = place(mesh.get(name)); g.setAttribute('transform', `translate(${x.toFixed(1)} ${y.toFixed(1)})`) }
    if (opening < CUT.end) {
      const s = opening < CUT.from ? 'An ordinary evening.' : opening < CUT.phones + 700 ? 'The power is out, and the mobile network with it.' : 'The phones can still reach each other.'
      if (status.textContent !== s) status.textContent = s
    } else tell()
  }
  const glow = () => playing ? 1 - ease(mesh.t, mail.arrived + 2600, mail.arrived + 3600) : 1

  /** The town in night.js: devices, bows between them, and the light that travels. */
  function scenery(t, all) {
    const u = layout.unit, lights = [], at = Object.fromEntries(all.map(n => [n.name, world(n)]))
    const index = Object.fromEntries(all.map((n, i) => [n.name, i]))
    const up = p => [p[0], p[1] + .06 * u, p[2]]
    for (const l of mesh.links.values()) {
      const a = at[l.a], b = at[l.b], grown = l.up ? 1 : ease(t, l.at, l.at + 500) // a new connection grows from one side: one device opens it
      const seen = Math.min(awake(index[l.a]), awake(index[l.b]))
      if (seen && grown) night.bow(a, b, { to: grown, color: l.lost ? [1, .36, .28, .7 * seen] : [...TEAL, .3 * seen], width: 1.9, lift: .16 })
    }
    if (mail.path && opening >= CUT.end) {
      const k = glow()
      for (let i = 1; k > 0 && i < mail.path.length; i++) {
        const a = at[mail.path[i - 1]], b = at[mail.path[i]]
        night.bow(a, b, { color: [...FIRE, .2 * k], width: 13, lift: .16 })
        night.bow(a, b, { color: [...FIRE, .95 * k], width: 2.6, lift: .16 })
        if (i < mail.path.length - 1) lights.push([...up(b), .16 * k])
      }
    }
    if (opening >= CUT.end) for (const h of mesh.air) {
      const a = at[h.from], b = at[h.to], k = clamp((t - h.start) / h.time), e = k * k * (3 - 2 * k), lift = Math.hypot(b[0] - a[0], b[2] - a[2]) * .16
      const p = night.up(a, b, e, lift), size = night.project(...p).size
      if (h.packet.kind === 'announce') night.spot(p, [...TEAL, .5], 9)
      else if (h.packet.kind === 'confirm') { night.bow(a, b, { from: Math.max(0, e - .3), to: Math.max(e, .02), color: [.75, 1, .95, .8], width: 2.4, lift: .16, fade: 0 }); night.spot(p, [.7, 1, .95, .9], 26) }
      else {
        night.bow(a, b, { from: Math.max(0, e - .55), to: Math.max(e, .02), color: [...FIRE, .3], width: 16, lift: .16, fade: 0 })
        night.bow(a, b, { from: Math.max(0, e - .55), to: Math.max(e, .02), color: [1, .84, .5, 1], width: 3.2, lift: .16, fade: 0 })
        night.spot(p, [...FIRE, 1], clamp(size * .62 * u, 44, 90))
        lights.push([p[0], p[1] + .05 * u, p[2], 1])
      }
    }
    const writing = opening >= CUT.end && !mail.arrived ? ease(t, mail.born, mail.born + 400) : 0
    const got = mail.arrived ? ease(t, mail.arrived, mail.arrived + 200) * (playing ? 1 - ease(t, mail.arrived + 3200, mail.arrived + 4200) * .999 : 1) : 0
    all.forEach((n, i) => {
      const p = up(at[n.name]), warm = n.name === FROM ? writing * .8 : n.name === TO ? got : 0, k = awake(i)
      if (!n.on) return night.spot(p, [.45, .5, .52, .35 * k], 14)
      const c = TEAL.map((v, j) => v + (FIRE[j] - v) * warm)
      night.spot(p, [...c, k], (n.machine ? 34 : 44) + 22 * warm)
      if (warm > .01) lights.push([p[0], p[1] + .12 * u, p[2], warm * (n.name === TO ? 1.05 : .6)])
      if (n.name === active) night.spot(p, [...TEAL, .7], 70)
    })
    const flicker = opening > CUT.flicker && opening < CUT.from ? .55 + .45 * Math.sign(Math.sin(opening / 23)) : 1
    night.draw({
      lights, power: opening < CUT.to ? flicker : 0, ahead: -2.7 + 5.4 * clamp((opening - CUT.from) / (CUT.to - CUT.from)),
      devices: all.map((n, i) => [at[n.name][0], at[n.name][2], n.on ? awake(i) : 0, opening < CUT.end ? clamp((opening - CUT.phones - i * 110) / 1500) : clamp((t - n.last) / 1500)]),
    })
  }
  /** Without WebGL: the same bows from the same camera, drawn as plain lines over a picture of the town. */
  function bend(a, b) {
    const p = place(a), q = place(b), lift = Math.hypot(a.x - b.x, a.y - b.y) / 100 * .32 * (p.size + q.size) / 2
    return { p, q, c: { x: (p.x + q.x) / 2, y: (p.y + q.y) / 2 - lift } }
  }
  const path = ({ p, q, c }) => `M${p.x.toFixed(1)} ${p.y.toFixed(1)}Q${c.x.toFixed(1)} ${c.y.toFixed(1)} ${q.x.toFixed(1)} ${q.y.toFixed(1)}`
  const along = ({ p, q, c }, k) => ['x', 'y'].map(v => p[v] * (1 - k) ** 2 + c[v] * 2 * k * (1 - k) + q[v] * k * k)
  function flat(t, all) {
    for (const l of mesh.links.values()) {
      const g = l.up ? 1 : ease(t, l.at, l.at + 500)
      pen.put('links', 'l' + l.a + l.b, 'path', { class: l.lost ? 'link lost' : 'link', fill: 'none', opacity: g, d: path(bend(mesh.get(l.a), mesh.get(l.b))) })
    }
    const lit = new Set(mail.path ?? [])
    if (mail.path && glow() > 0) pen.put('trail', 'trail', 'path', { class: 'trail', opacity: glow(), d: mail.path.slice(1).map((n, i) => path(bend(mesh.get(mail.path[i]), mesh.get(n)))).join('') })
    for (const h of mesh.air) {
      const [cx, cy] = along(bend(mesh.get(h.from), mesh.get(h.to)), ease(t, h.start, h.start + h.time)), r = { announce: 2, confirm: 5, message: 8 }[h.packet.kind]
      if (r === 8) pen.put('trail', 'g' + h.packet.id + h.from + h.to, 'circle', { cx, cy, r: 44, fill: 'url(#warm)' })
      pen.put('dots', 'p' + h.packet.id + h.from + h.to, 'circle', { class: r === 8 ? 'letter' : 'dot', cx, cy, r })
    }
    for (const n of all) {
      const { x, y } = place(n)
      if (n.on) pen.put('range', 'r' + n.name, 'circle', { cx: x, cy: y, r: n.name === active ? 58 : 38, fill: lit.has(n.name) && glow() > .5 ? 'url(#warm)' : 'url(#teal)' })
      pen.put('nodes', 'd' + n.name, 'circle', { class: 'dev' + (n.on ? '' : ' off'), cx: x, cy: y, r: 5.500 })
    }
  }
  const ruler = document.createElement('canvas').getContext('2d')
  function say(key, n, text, opacity) {
    ruler.font = '600 14px "Atkinson Next", system-ui, sans-serif'
    const w = ruler.measureText(text).width + 28, { x, y } = place(n)
    if (opacity > 0) bubble(pen, key, clamp(x - 24, 10, width - w - 10), y - 40 - 6 * (1 - opacity), text, { opacity, w })
  }

  // ---- Visitors move devices and switch them off ----
  function label(name) {
    const n = mesh.get(name), near = mesh.neighbours(name)
    hits.get(name).setAttribute('aria-label', `${name}, ${n.on ? 'on' : 'off'}${near.length ? ', connected to ' + list(near) : n.on ? ', not connected' : ''}`)
    hits.get(name).setAttribute('aria-pressed', String(n.on))
  }
  function touched() {
    opening = CUT.end
    if (story !== null) { // the visitor takes over: bring everybody back that the demo switched off
      const d = mesh.get(layout.demo)
      if (!d.on && active !== layout.demo) mesh.toggle(layout.demo)
      story = null
    }
    note = ''
  }
  function settle() { // after a change: start a fresh message, so that its effect shows
    if (mail.confirmed || mail.arrived) write()
    mail.next = mesh.t + 1300
    speakNext = true
    if (!playing) still()
    else tell()
    for (const n of hits.keys()) label(n)
  }
  /** Without animation: run the model ahead and show where the message went. */
  function still() {
    for (let i = 0; i < 60; i++) mesh.step(100)
    write()
    for (let i = 0; i < 160 && !mail.confirmed; i++) { work(); mesh.step(50) }
    tell()
    if (speakNext) { live.textContent = status.textContent; speakNext = false }
    draw()
  }
  function toggle(name) {
    active = name
    touched()
    mesh.toggle(name)
    note = `${name} is ${mesh.get(name).on ? 'on again' : 'off'}. `
    mesh.step(50)
    settle()
    draw()
  }
  function move(name, x, y) {
    const n = mesh.get(name)
    n.x = clamp(x, 14, layout.w - 14)
    n.y = clamp(y, -60, layout.h - 10)
  }
  function under(e) { // the point of the layout under the pointer
    const r = svg.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top
    return eye.unproject(x, y, .1).map(v => v * 100)
  }
  function makeHit(name) {
    const g = document.createElementNS('http://www.w3.org/2000/svg', 'g')
    g.setAttribute('class', 'hit')
    g.setAttribute('tabindex', '0')
    g.setAttribute('role', 'button')
    g.innerHTML = '<circle r="24"/>'
    let drag = null
    // Dragging a device must not scroll the page. (touch-action does not work on parts of an SVG.)
    g.addEventListener('touchstart', e => e.preventDefault(), { passive: false })
    g.addEventListener('pointerdown', e => {
      if (e.button) return
      g.setPointerCapture(e.pointerId)
      drag = { x: e.clientX, y: e.clientY, from: under(e), nx: mesh.get(name).x, ny: mesh.get(name).y, moved: false }
      active = name
    })
    g.addEventListener('pointermove', e => {
      if (!drag) return
      const dx = e.clientX - drag.x, dy = e.clientY - drag.y
      if (!drag.moved && Math.hypot(dx, dy) < 5) return
      if (!drag.moved) touched()
      drag.moved = true
      const now = under(e)
      move(name, drag.nx + now[0] - drag.from[0], drag.ny + now[1] - drag.from[1])
      if (!playing) { mesh.step(50); draw() }
    })
    const end = e => {
      if (!drag) return
      const d = drag
      drag = null
      if (d.moved) settle()
      else if (e.type === 'pointerup') toggle(name)
    }
    g.addEventListener('pointerup', end)
    g.addEventListener('pointercancel', end)
    g.addEventListener('focus', () => { active = name; label(name); if (!playing) draw() })
    g.addEventListener('blur', () => { active = null; if (!playing) draw() })
    g.addEventListener('keydown', e => {
      const by = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key]
      if (!by && e.key !== 'Enter' && e.key !== ' ') return
      e.preventDefault()
      if (!by) return toggle(name)
      touched()
      const n = mesh.get(name), step = e.shiftKey ? 60 : 20
      move(name, n.x + by[0] * step, n.y + by[1] * step)
      mesh.step(50)
      settle()
      draw()
    })
    pen.layers.hit.append(g)
    hits.set(name, g)
  }

  // ---- Setup ----
  function reset(showOpening = false) {
    const was = [...hits.keys()].join()
    mesh = new Mesh(layout.range)
    for (const [name, [x, y]] of Object.entries(layout.at)) mesh.add(name, x, y, name === 'Sensor')
    mesh.onDelivered = deliver
    if (Object.keys(layout.at).join() !== was) {
      for (const g of hits.values()) g.remove()
      hits.clear()
      Object.keys(layout.at).forEach(makeHit)
    }
    sent = 0
    story = 0
    note = ''
    active = null
    for (let i = 0; i < 160; i++) mesh.step(100) // everybody has met before the page opens
    mesh.air = []
    write()
    for (const n of hits.keys()) label(n)
    opening = playing && night && showOpening ? 0 : CUT.end
    if (playing) draw()
    else still()
  }
  // Leave room for the message above the destination and the names below the devices.
  function frame() {
    const camera = layout.camera
    eye.set(camera)
    eye.look([0, 0])
    const points = Object.values(layout.at).map(([x, y]) => Y({ x, y }))
    const first = Math.min(...points), last = Math.max(...points)
    const top = 73, bottom = height - 36
    const zoom = clamp((bottom - top) / (last - first), .5, 1)
    const mid = (1 - camera.shift) * height / 2
    const center = (top + bottom) / 2 + (mid - (first + last) / 2) * zoom
    eye.set({ ...camera, zoom, shift: 1 - 2 * center / height })
  }
  function resize() {
    width = box.clientWidth
    height = box.clientHeight
    if (!width) return
    const l = LAYOUTS.find(l => width >= l.from)
    eye.size(width, height)
    const changed = l !== layout
    if (changed) {
      layout = l
      if (night) {
        const u = l.unit
        night.build({ unit: u, range: l.range / 100, towns: l.towns, clear: Object.values(l.at).map(([x, y]) => [(x - l.w / 2) / 100, (y - l.h / 2) / 100]), camera: l.camera })
      }
    }
    frame()
    if (changed) reset()
    else draw()
  }
  function play(on) {
    playing = on
    pauseButton.classList.toggle('on', on)
    pauseButton.setAttribute('aria-label', on ? 'Pause' : 'Play')
  }

  play(playing)
  resize()
  const observer = new ResizeObserver(resize)
  observer.observe(box)
  let slow = 0
  onScreen(box, ms => {
    if (!playing) return
    clock += ms
    slow = ms > 30 ? slow + 1 : Math.max(0, slow - .5)
    if (night && slow > 40) { night.calmer(); slow = 0 } // fewer pixels on a slow device
    sway.x += (sway.toX - sway.x) * Math.min(1, ms / 400)
    sway.y += (sway.toY - sway.y) * Math.min(1, ms / 400)
    if (opening < CUT.end) {
      opening += ms
      if (opening >= CUT.end) write()
    } else for (let left = ms; left > 0; left -= 25) { mesh.step(Math.min(left, 25)); work() }
    draw()
  })
  if (matchMedia('(hover: hover)').matches) root.addEventListener('pointermove', e => {
    sway.toX = (e.clientX / innerWidth - .5) * .5
    sway.toY = (e.clientY / innerHeight - .5) * -.22
  }, { passive: true })
  root.querySelector('.controls').hidden = false
  sendButton.addEventListener('click', () => { touched(); write(); speakNext = true; if (!playing) still() })
  pauseButton.addEventListener('click', () => play(!playing))
  resetButton.addEventListener('click', () => { live.textContent = ''; if (!playing && !reduced.matches) play(true); reset(true) })
  reduced.addEventListener('change', () => { play(!reduced.matches); if (!playing) still() })
}
