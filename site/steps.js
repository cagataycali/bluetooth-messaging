// The six pictures of "How it works", and the one about agents. Each is a function of time, modelled on the real protocol; what is
// simplified is said in the text next to it. Coordinates: 360 x 250.
import { ease, clamp, mix, device, shine, letter, line, bubble, tick, cross } from './draw.js'

const LAYERS = ['glow', 'back', 'links', 'dots', 'nodes', 'top']
const move = (a, b, k) => [mix(a[0], b[0], k), mix(a[1], b[1], k)]
const text = (p, key, cls, x, y, s, opacity = 1, layer = 'nodes') => p.put(layer, key, 'text', { class: cls, x, y, opacity }, s)

// ---- 1. Devices find each other ----
const discover = {
  marks: [0, 4600, 7400], end: 13000, hold: [3400, 6600, 12000], layers: LAYERS,
  draw(p, t) {
    const R = 150, a = [98, 92], b = [mix(352, 262, ease(t, 1500, 4600)), 92]
    for (const [k, n, off] of [['a', a, 0], ['b', b, 650]]) {
      p.put('back', 'area' + k, 'circle', { class: 'range', cx: n[0], cy: n[1], r: R })
      if (t < 7400) for (let i = 0; i < 2; i++) { // both call out again and again
        const k2 = ((t + off + i * 900) % 1800) / 1800
        p.put('back', 'wave' + k + i, 'circle', { class: 'wave', cx: n[0], cy: n[1], r: 14 + k2 * (R - 14), opacity: (1 - k2) * .8 })
      }
    }
    const k = ease(t, 4900, 6200)
    if (k) line(p, 'l', a, move(a, b, k))
    device(p, 'A', ...a, 'Ada', { r: 18 })
    device(p, 'B', ...b, 'Ben', { r: 18 })
    if (t > 7400) {
      card(p, 'ca', move([a[0], 218], [b[0], 218], ease(t, 8000, 9700)), 'Ada', 0b101110011)
      card(p, 'cb', move([b[0], 178], [a[0], 178], ease(t, 8000, 9700)), 'Ben', 0b010101110)
    }
    if (t > 9900) { tick(p, 'ka', a[0] + 16, a[1] - 22, ease(t, 9900, 10200)); tick(p, 'kb', b[0] + 16, b[1] - 22, ease(t, 10100, 10400)) }
  },
}
/** An introduction: name, a pattern that stands for the keys, and a signature. */
function card(p, key, [x, y], name, seed) {
  p.put('top', key, 'rect', { class: 'card', x: x - 56, y: y - 16, width: 112, height: 33, rx: 9 })
  text(p, key + 'n', 'cardname', x - 45, y + 5, name, 1, 'top')
  keyPattern(p, key + 'k', x + 1, y + .5, seed, 1, 5.4)
  p.put('top', key + 's', 'path', { class: 'sign', d: `M${x + 19} ${y + 4}c4-12 6-8 5-1s5-9 7-5 3 4 12-1` })
}
/** A small pattern that stands for a key: the same pattern means the same key. */
function keyPattern(p, key, x, y, seed, opacity = 1, s = 5) {
  let d = ''
  for (let i = 0; i < 9; i++) if (seed >> i & 1) d += `M${(x + (i % 3 - 1.5) * s).toFixed(1)} ${(y + (Math.floor(i / 3) - 1.5) * s).toFixed(1)}h${s}v${s}h-${s}z`
  p.put('top', key, 'path', { class: 'key', d, opacity })
}

// ---- 2. Your network grows through your neighbours ----
const grow = (() => {
  const at = { Ada: [40, 106], Ben: [112, 54], Fay: [116, 156], Cem: [192, 104], Dana: [262, 66], Eli: [318, 114] }
  const links = [['Ada', 'Ben'], ['Ada', 'Fay'], ['Ben', 'Cem'], ['Fay', 'Cem'], ['Cem', 'Dana'], ['Dana', 'Eli']]
  const near = n => links.flatMap(([a, b]) => a === n ? [b] : b === n ? [a] : [])
  const STEP = 1100
  const order = [['Ben', 300], ['Fay', 900], ['Cem', 4000], ['Dana', 8200], ['Eli', 9300]]
  const steps = [], known = {} // every copy of every introduction, and when Ada learns of somebody
  for (const [who, start] of order) {
    const first = { [who]: start }, queue = [[who, start, null]]
    while (queue.length) {
      const [n, t, from] = queue.shift()
      for (const o of near(n)) {
        if (o === from) continue
        const time = STEP * (n === 'Fay' || o === 'Fay' ? 1.18 : 1), again = first[o] !== undefined && first[o] <= t + time
        steps.push({ who, from: n, to: o, t, time, again })
        if (again) continue
        first[o] = t + time
        queue.push([o, t + time, n])
      }
    }
    known[who] = first.Ada
  }
  const hops = { Ben: 'in your range', Fay: 'in your range', Cem: 'via 1 device', Dana: 'via 2 devices', Eli: 'via 3 devices' }
  return {
    marks: [0, 3600, 6600, 8200], end: 16500, hold: [2600, 5500, 7200, 15500], layers: LAYERS,
    draw(p, t) {
      p.put('back', 'area', 'circle', { class: 'range mine', cx: at.Ada[0], cy: at.Ada[1], r: 108 })
      for (const [a, b] of links) line(p, a + b, at[a], at[b])
      for (const n in at) {
        const k = n === 'Ada' || t > known[n]
        device(p, n, ...at[n], n, { dim: !k, note: n === 'Ada' ? 'this is you' : k ? hops[n] : '' })
      }
      for (const s of steps) {
        const k = (t - s.t) / s.time
        if (k < 0 || k > 1.5 || (k > 1 && !s.again)) continue
        const [x, y] = move(at[s.from], at[s.to], s.again ? Math.min(k, .8) : k)
        const o = k > 1 ? 1 - (k - 1) * 2 : 1
        p.put('top', 'c' + s.who + s.from + s.to, 'circle', { class: 'intro', cx: x, cy: y, r: 8.5, opacity: o })
        text(p, 'i' + s.who + s.from + s.to, 'introname', x, y + 3.4, s.who[0], o, 'top')
        if (s.again && k > .8 && s.who === 'Cem') cross(p, 'x' + s.who + s.from + s.to, x, y - 15, o)
      }
      const n = Object.values(known).filter(v => t > v).length
      text(p, 'sum', 'sum', 180, 238, n ? `You know ${n} ${n > 1 ? 'people' : 'person'}, ${Math.min(n, 2)} of them in your own range` : 'You know nobody yet')
    },
  }
})()

// ---- 3. Relays carry what they cannot read ----
const seal = {
  marks: [0, 5200, 8200, 12200], end: 17000, hold: [2600, 7600, 10400, 16200], layers: LAYERS,
  draw(p, t) {
    const A = [60, 42], B = [180, 42], C = [300, 42]
    line(p, 'ab', A, B); line(p, 'bc', B, C)
    device(p, 'A', ...A, 'Ada'); device(p, 'B', ...B, 'Ben', { note: 'in between' }); device(p, 'C', ...C, 'Cem')
    const way = (a, b, k) => k < .5 ? move(a, B, k * 2) : move(B, b, k * 2 - 1)
    ;[[A, C, 300], [C, A, 1900], [A, C, 3500]].forEach(([a, b, at], i) => { // the three messages of the handshake
      if (t < at || t > at + 1500) return
      const [x, y] = way(a, b, ease(t, at, at + 1500))
      p.put('top', 'h' + i, 'circle', { class: 'intro', cx: x, cy: y, r: 9 })
      text(p, 'hn' + i, 'introname', x, y + 3.5, String(i + 1), 1, 'top')
    })
    const boxes = [['a', A, 'Ada’s phone'], ['b', B, 'Ben’s phone'], ['c', C, 'Cem’s phone']]
    for (const [k, n] of boxes) p.put('back', 'box' + k, 'rect', { class: 'screen', x: n[0] - 56, y: 104, width: 112, height: 134, rx: 12 })
    const key = ease(t, 5300, 5900)
    if (key) {
      for (const [k, n] of [boxes[0], boxes[2]]) { keyPattern(p, 'key' + k, n[0] - 34, 127, 0b110011101, key, 7); text(p, 'kt' + k, 'small start', n[0] - 16, 131, 'shared key', key) }
      text(p, 'ktb', 'small', B[0], 131, 'no key', key)
    } else {
      const step = t > 3500 ? 3 : t > 1900 ? 2 : 1
      text(p, 'hs', 'small', B[0], 131, `passes on ${step} of 3`)
      for (const n of [A, C]) text(p, 'own' + n[0], 'small', n[0], 131, 'keeps own secret')
    }
    if (t > 8200) {
      bubble(p, 'am', A[0] - 49, 172, 'To the bridge!', { w: 98, opacity: ease(t, 8200, 8500) })
      const k = ease(t, 8900, 11600)
      if (t < 11700) letter(p, 'm', ...(k < .5 ? move(A, B, k * 2) : move(B, C, k * 2 - 1)), { w: 25, sealed: k > .06 })
    }
    if (t > 10100) {
      const o = ease(t, 10100, 10400)
      text(p, 'b1', 'small', B[0], 152, 'from Ada, to Cem', o)
      for (let i = 0; i < 4; i++) { // the bytes run in, then stand still
        let s = ''
        for (let k = 0; k < 5; k++) { const now = t < 10500 + (i * 5 + k) * 55 ? Math.floor(t / 70) : 0; s += (k ? ' ' : '') + (Math.abs(Math.sin(i * 53 + k * 17 + now * 7 + 3) * 4096 | 0) % 256).toString(16).padStart(2, '0') }
        text(p, 'b2' + i, 'code', B[0], 173 + i * 15, s, o)
      }
    }
    if (t > 12200) {
      const o = ease(t, 12200, 12500), back = ease(t, 12900, 15000)
      bubble(p, 'cm', C[0] - 49, 172, 'To the bridge!', { w: 98, opacity: o })
      if (back < 1) tick(p, 'ack', ...(back < .5 ? move(C, B, back * 2) : move(B, A, back * 2 - 1)), o)
      else { tick(p, 'ack', A[0] - 30, 208); text(p, 'done', 'small start', A[0] - 17, 212, 'Delivered') }
    }
  },
}

// ---- 4. A photo in pieces ----
const pieces = (() => {
  const W = 16, H = 12, S = 9, N = W * H, GAP = 34, FLY = 820, BACK = 420, START = 2600
  const lost = new Set([86, 87, 88, 121])
  // Like the library: what three later confirmations have overtaken is gone and goes out again, before new pieces.
  const sends = [], arrived = []
  {
    const again = []
    let next = 0, at = START
    while (next < N || again.length || sends.some(s => s.lost && !s.repaired)) {
      const due = again.findIndex(r => r.t <= at)
      if (due >= 0) { const r = again.splice(due, 1)[0]; sends.push({ i: r.i, t: at, again: true }); r.from.repaired = true } else if (next < N) {
        const s = { i: next, t: at, lost: lost.has(next) }
        sends.push(s)
        if (s.lost) again.push({ i: next, t: at + 3 * GAP + FLY + BACK, from: s })
        next++
      }
      at += GAP
    }
    for (const s of sends) if (!s.lost) arrived[s.i] = s.t + FLY
  }
  const done = Math.max(...arrived), noticed = START + 86 * GAP + FLY + 3 * GAP
  const L = [18, 48], R = [198, 48], cell = (o, i) => [o[0] + (i % W) * S, o[1] + Math.floor(i / W) * S]
  return {
    marks: [0, START, noticed, done], end: done + 4200, hold: [2200, START + 62 * GAP, noticed + 420, done + 2600], layers: LAYERS,
    draw(p, t) {
      const cut = ease(t, 700, 1700), size = { width: W * S, height: H * S }, grid = `M${Array.from({ length: W - 1 }, (_, i) => `${L[0] + (i + 1) * S} ${L[1]}v${H * S}`).join('M')}M${Array.from({ length: H - 1 }, (_, i) => `${L[0]} ${L[1] + (i + 1) * S}h${W * S}`).join('M')}`
      const tiles = (o, list) => list.map(i => { const [x, y] = cell(o, i); return `M${x} ${y}h${S}v${S}h-${S}z` }).join('')
      const clip = (id, d) => { const c = p.put('back', id, 'clipPath', { id }, undefined, '<path></path>').firstChild; if (c.getAttribute('d') !== d) c.setAttribute('d', d) }
      for (const [k, o, name] of [['l', L, 'Ada’s photo'], ['r', R, 'on Ben’s phone']]) {
        p.put('glow', 'frame' + k, 'rect', { class: 'screen', x: o[0] - 5, y: o[1] - 5, width: W * S + 10, height: H * S + 10, rx: 9 })
        text(p, 'name' + k, 'name', o[0] + W * S / 2, 30, name)
      }
      const all = Array.from({ length: N }, (_, i) => i), sent = new Set(sends.filter(s => t >= s.t).map(s => s.i))
      clip('kept', tiles(L, all.filter(i => !sent.has(i))))
      clip('got', tiles(R, all.filter(i => t >= arrived[i])))
      p.put('back', 'ghost', 'use', { href: '#photo', x: L[0], y: L[1], ...size, opacity: .2 })
      p.put('back', 'left', 'use', { href: '#photo', x: L[0], y: L[1], ...size, 'clip-path': 'url(#kept)' })
      p.put('back', 'right', 'use', { href: '#photo', x: R[0], y: R[1], ...size, 'clip-path': 'url(#got)' })
      if (cut) p.put('back', 'grid', 'path', { class: 'grid', d: grid, opacity: cut })
      for (const i of lost) if (t < arrived[i] && t > START + i * GAP + FLY + 3 * GAP) { const [u, v] = cell(R, i); p.put('top', 'gap' + i, 'rect', { class: 'gap', x: u + 1, y: v + 1, width: S - 2, height: S - 2 }) }
      for (const s of sends) {
        const k = (t - s.t) / FLY, a = cell(L, s.i), b = cell(R, s.i), lift = (s.i * 5 % 7 - 3) * 9
        if (k < 0 || k > 1 || (s.lost && k > .62)) {
          if (s.lost && k > .62 && k < 1.5) cross(p, 'x' + s.i, mix(a[0], b[0], .5) + 4, mix(a[1], b[1], .5) + 4 + lift, 1 - ease(k, 1, 1.5))
          continue
        }
        const x = mix(a[0], b[0], ease(k, 0, 1)), y = mix(a[1], b[1], k) + Math.sin(k * Math.PI) * lift, key = 'f' + s.i + (s.again ? 'b' : '')
        if (s.again) shine(p, key + 'g', x + S / 2, y + S / 2, 20, 1, true, 'dots')
        p.put('top', key, 'svg', { x, y, width: S, height: S, viewBox: `${s.i % W * S} ${Math.floor(s.i / W) * S} ${S} ${S}` }, undefined, `<use href="#photo" width="${W * S}" height="${H * S}"/>`)
        p.put('top', key + 'e', 'rect', { class: s.again ? 'piece again' : 'piece', x, y, width: S, height: S, rx: 1 })
      }
      const have = arrived.filter(v => t >= v).length
      text(p, 'n', 'sum', 180, 196, t < 700 ? 'One photo, 200 KB' : t < START ? 'becomes 455 pieces of 440 bytes' : have < N ? `${Math.round(have / N * 100)} % confirmed` : 'All pieces are there')
      if (t > done + 900) tick(p, 'ok', 106, 192, ease(t, done + 900, done + 1200))
      p.put('back', 'bar', 'rect', { class: 'bar', x: 98, y: 212, width: 164, height: 5, rx: 2.5 })
      p.put('nodes', 'fill', 'rect', { class: 'fill', x: 98, y: 212, width: 164 * have / N, height: 5, rx: 2.5 })
    },
  }
})()

// ---- 5. Talking ----
const talk = (() => {
  const N = 9, W = 25, TIME = 520, LEFT = 14, LOST = 5 // one packet is 60 ms of speech, drawn as 520 ms
  const delay = [300, 420, 250, 560, 300, 0, 480, 280, 330] // uneven, as on a real radio
  const start = TIME * 3 + 760 // playing begins when three packets are there
  const height = i => 5 + 15 * Math.abs(Math.sin(i * 1.7 + 1) * Math.cos(i * .61)) // speech, more or less
  const X = i => LEFT + i * W, shift = start / TIME * W
  const bars = (p, key, x, y, i, cls, opacity = 1) => {
    let d = ''
    for (let b = 0; b < 3; b++) { const h = height(i * 3 + b); d += `M${(x + 5 + b * 7).toFixed(1)} ${(y - h).toFixed(1)}v${(2 * h).toFixed(1)}` }
    p.put('nodes', key, 'path', { class: 'wavebar ' + cls, d, opacity })
  }
  const end = N * TIME
  return {
    marks: [0, start - 900, TIME * (LOST + 1), start + end], end: start + end + 3600, hold: [TIME * 2.6, start + TIME * 1.4, start + TIME * (LOST + .6), start + end + 2400], layers: LAYERS,
    draw(p, t) {
      const talking = t < end, playing = t > start && t < start + end, over = t >= start + end
      text(p, 'a', 'name start', 14, 22, talking ? 'Ada holds the button and talks' : 'Ada has let go')
      text(p, 'b', 'name start', 14, 236, t < start ? 'Ben’s phone collects three packets first' : playing ? 'Ben hears Ada' : 'Now Ben can talk')
      const lane = { class: 'lane', height: 56, rx: 10 }
      p.put('back', 'la', 'rect', { ...lane, x: LEFT - 6, y: 34, width: N * W + 10 })
      p.put('back', 'lb', 'rect', { ...lane, x: LEFT + shift - 6, y: 160, width: N * W + 10 })
      for (let i = 0; i < N; i++) {
        const sent = (i + 1) * TIME, x = X(i), to = x + shift, k = (t - sent) / (delay[i] + 260)
        if (t > i * TIME) bars(p, 'w' + i, x, 62, i, t > sent ? 'sent' : 'live', clamp((t - i * TIME) / TIME * 1.4))
        if (t > sent) p.put('nodes', 'cut' + i, 'path', { class: 'cut', d: `M${x + W} 40v44` })
        if (k > 0 && k < (i === LOST ? .55 : 1)) {
          const e = ease(k, 0, 1)
          p.put('top', 'p' + i, 'rect', { class: 'packet', x: mix(x, to, e) + 2, y: mix(76, 170, e), width: W - 5, height: 15, rx: 3 })
        }
        if (i === LOST) {
          if (k >= .55 && t < start + (LOST + 2) * TIME) cross(p, 'x', mix(x, to, .57) + 12, 130)
          if (t > start + i * TIME) { p.put('back', 'hole', 'rect', { class: 'hole', x: to - 1, y: 166, width: W, height: 44, rx: 3 }); bars(p, 'r' + i, to, 188, i - 1, 'guess') }
        } else if (k >= 1) bars(p, 'r' + i, to, 188, i, t > start + i * TIME ? 'heard' : 'sent')
      }
      if (playing) p.put('top', 'head', 'path', { class: 'head', d: `M${(LEFT + shift + (t - start) / TIME * W).toFixed(1)} 154v68` })
      // the button on the phone
      if (talking) for (let i = 0; i < 2; i++) { const k = ((t + i * 700) % 1400) / 1400; p.put('back', 'pulse' + i, 'circle', { class: 'wave', cx: 304, cy: 62, r: 22 + k * 22, opacity: (1 - k) * .7 }) }
      shine(p, 'bg', 304, 62, 62, talking ? 1 : .25)
      p.put('nodes', 'button', 'circle', { class: talking ? 'press' : 'press dim', cx: 304, cy: 62, r: talking ? 22 : 25 })
      p.put('top', 'mic', 'path', { class: 'mic' + (talking ? '' : ' dim'), d: 'M304 52v12m-7-3a7 7 0 0 0 14 0m-7 7v5' })
      text(p, 'press', 'small', 304, 102, talking ? 'held down' : playing ? 'Ada is talking' : over ? 'free' : '')
    },
  }
})()

// ---- 6. Finding each other ----
const compass = (() => {
  const A = [72, 176], D = [270, 106] // Ada on the map, and the dial; one unit is a metre
  const between = [[138, 66], [114, 100], [94, 138]] // other people's phones, about 40 m apart
  const path = t => { // where Ben walks on the map
    const k = ease(t, 4600, 11500), l = ease(t, 11500, 14000)
    return k < 1 ? [mix(150, 122, k) + Math.sin(k * 5) * 6, mix(28, 118, k)] : [mix(122 + Math.sin(5) * 6, A[0] + 25, l), mix(118, A[1] - 3, l)]
  }
  const EVERY = 1200 // 3 s in reality
  return {
    marks: [0, 3400, 8000, 12600], end: 19000, hold: [2800, 6080, 10900, 17500], layers: LAYERS,
    draw(p, t) {
      p.put('back', 'map', 'rect', { class: 'land', x: 8, y: 8, width: 160, height: 234, rx: 14 })
      p.put('back', 'path', 'path', { class: 'trackway', d: 'M152 12C160 60 130 80 118 112S84 160 80 242' })
      const sharing = t > 1500, B = path(t), last = t > 3400 ? Math.floor((t - 3400) / EVERY) * EVERY + 3400 : 0
      const got = last ? path(t - last > 700 ? last : last - EVERY) : null, know = t > 4100
      const dx = got ? got[0] - A[0] : 0, dy = got ? A[1] - got[1] : 0
      const dist = Math.max(0, Math.hypot(dx, dy) - 19), near = know && dist < 14 // the discs are larger than people
      const way = [B, ...between.filter(q => q[1] > B[1] + 14), A]
      if (sharing && !near) way.slice(1).forEach((q, i) => line(p, 'way' + (way.length - i), way[i], q))
      between.forEach((q, i) => p.put('nodes', 'between' + i, 'circle', { class: 'press dim', cx: q[0], cy: q[1], r: 4.5 }))
      device(p, 'A', ...A, 'Ada', { r: 9 })
      device(p, 'B', ...B, 'Ben', { r: 9 })
      if (sharing && last && t - last < 700) {
        const k = clamp((t - last) / 700) * (way.length - 1), i = Math.min(Math.floor(k), way.length - 2)
        const [x, y] = move(way[i], way[i + 1], k - i)
        letter(p, 'pos', x, y, { w: 13, sealed: true })
      }
      // Ada's phone: up is where it points. Rings at 10 m, 100 m and 1 km.
      const turn = ease(t, 8600, 10200) * -38
      for (const [i, n] of [[1, '10 m'], [2, '100 m'], [3, '1 km']]) {
        p.put('back', 'ring' + i, 'circle', { class: 'ring', cx: D[0], cy: D[1], r: i * 26 })
        text(p, 'rt' + i, 'tiny halo', D[0], D[1] + i * 26 - 3, n, 1, 'back')
      }
      const north = (turn - 90) * Math.PI / 180
      text(p, 'north', 'tiny strong', D[0] + Math.cos(north) * 89, D[1] + Math.sin(north) * 89 + 3, 'N', 1, 'back')
      p.put('nodes', 'me', 'path', { class: 'me', d: `M${D[0]} ${D[1] - 8}l6 14-6-4-6 4z` })
      if (know && !near) {
        const a = Math.atan2(dx, dy) + turn * Math.PI / 180, r = clamp(Math.log10(Math.max(dist, 1)) * 26, 10, 78)
        const x = D[0] + Math.sin(a) * r, y = D[1] - Math.cos(a) * r
        p.put('links', 'ray', 'line', { class: 'ray', x1: D[0], y1: D[1], x2: x, y2: y })
        shine(p, 'beng', x, y, 30, 1)
        p.put('top', 'ben', 'circle', { class: 'key', cx: x, cy: y, r: 8 })
        p.put('top', 'beni', 'text', { class: 'initial dark', x, y: y + 3, 'font-size': 8.5 }, 'B')
      }
      const bars = !know ? 0 : near ? 4 : dist < 25 ? 3 : dist < 40 ? 2 : dist < 55 ? 1 : 0 // only within direct range
      for (let i = 0; i < 4; i++) p.put('nodes', 'bar' + i, 'rect', { class: i < bars ? 'fill' : 'bar', x: 255 + i * 8, y: 240 - i * 4, width: 5, height: 5 + i * 4, rx: 1 })
      const words = near ? ['Too close for GPS.', 'Follow the signal bars.'] : know ? [`Ben, ${dist > 100 ? Math.round(dist / 10) * 10 : Math.round(dist)} m`, 'position from GPS'] : sharing ? ['Ben shares with Ada', 'for one hour'] : ['Nobody shares', 'a position']
      text(p, 'w1', 'sum', D[0], 208, words[0])
      text(p, 'w2', 'tiny', D[0], 221, words[1])
    },
  }
})()

// ---- Agents that ask each other, see agents/PROTOCOL.md ----
const agents = {
  marks: [0, 3400, 6900, 10600], end: 17000, hold: [2700, 5200, 9600, 16000], layers: LAYERS,
  draw(p, t) {
    const A = [42, 40], S = [136, 40], B = [224, 40], G = [314, 40]
    const pairs = [[A, S], [S, B], [B, G]]
    pairs.forEach(([a, b], i) => line(p, 'l' + i, a, b))
    device(p, 'A', ...A, 'Ada')
    device(p, 'S', ...S, 'Scout', { machine: true, note: 'agent' })
    device(p, 'B', ...B, 'Ben', { note: 'in between' })
    device(p, 'G', ...G, 'Barn', { machine: true, note: 'agent' })
    const travel = (key, at, time, way) => {
      if (t < at || t > at + time) return
      const k = ease(t, at, at + time) * (way.length - 1), i = Math.min(Math.floor(k), way.length - 2)
      letter(p, key, ...move(way[i], way[i + 1], k - i), { sealed: true })
    }
    p.put('back', 'chat', 'rect', { class: 'screen', x: 6, y: 116, width: 146, height: 122, rx: 12 })
    p.put('back', 'work', 'rect', { class: 'screen', x: 208, y: 116, width: 146, height: 122, rx: 12 })
    text(p, 'chat-t', 'small start', 16, 134, 'Ada’s normal chat')
    text(p, 'work-t', 'small start', 218, 134, 'What Barn receives')
    const says = (key, x, y, s, at, w) => t > at && bubble(p, key, x, y, s, { w, opacity: ease(t, at, at + 250) })
    says('q', 22, 158, 'Is the gate open?', 600, 122)
    travel('m1', 1100, 1100, [A, S])
    const busy = (key, n, from, to) => { // the model on this machine is working
      if (t > from && t < to) for (let i = 0; i < 3; i++) p.put('top', key + i, 'circle', { class: 'fill', cx: n[0] - 8 + i * 8, cy: n[1] - 24, r: 2.6, opacity: .25 + .75 * Math.max(0, Math.sin((t - i * 180) / 190)) })
    }
    busy('s', S, 2200, 3500)
    travel('m2', 3500, 2300, [S, B, G])
    if (t > 5800) {
      const o = ease(t, 5800, 6100)
      text(p, 'j1', 'code start', 218, 156, 'ask 9f2c…', o)
      text(p, 'j2', 'code start', 218, 170, 'from Scout', o)
    }
    says('g', 218, 192, 'Is the gate open?', 5900, 122)
    busy('g', G, 6300, 8300)
    if (t > 8300) text(p, 'j3', 'code start', 218, 224, 'answer 9f2c…', ease(t, 8300, 8600))
    travel('m3', 8500, 2100, [G, B, S])
    busy('s2', S, 10600, 11800)
    travel('m4', 11900, 1100, [S, A])
    says('a', 14, 200, 'No, closed at 6 pm', 13000, 128)
  },
}

export const SCENES = { discover, grow, seal, pieces, talk, compass, agents }
