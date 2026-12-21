// Small helpers shared by all animations.
const NS = 'http://www.w3.org/2000/svg'
export const reduced = matchMedia('(prefers-reduced-motion: reduce)')
export const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v))
export const mix = (a, b, t) => a + (b - a) * t
/** 0 before a, 1 after b, smooth in between. */
export const ease = (t, a, b) => { const x = clamp((t - a) / (b - a)); return x * x * (3 - 2 * x) }

/** Draws into an SVG without rebuilding it: each frame names the shapes it wants, and shapes that were
 * not named disappear. So a scene is a plain function of time and can be shown at any moment. */
export class Pen {
  constructor(svg, layers) {
    svg.replaceChildren()
    this.nodes = new Map()
    this.frame = 0
    this.layers = Object.fromEntries(layers.map(name => {
      const g = svg.appendChild(document.createElementNS(NS, 'g'))
      return [name, g]
    }))
  }
  begin() { this.frame++ }
  end() { for (const [key, n] of this.nodes) if (n.frame !== this.frame) { n.el.remove(); this.nodes.delete(key) } }
  put(layer, key, tag, attrs, text, inside) {
    let n = this.nodes.get(key)
    if (!n) {
      n = { el: this.layers[layer].appendChild(document.createElementNS(NS, tag)), was: {} }
      this.nodes.set(key, n)
      if (inside) n.el.innerHTML = inside
    }
    n.frame = this.frame
    for (const name in attrs) {
      const v = typeof attrs[name] === 'number' ? Math.round(attrs[name] * 100) / 100 : attrs[name]
      if (n.was[name] !== v) n.el.setAttribute(name, n.was[name] = v)
    }
    if (text !== undefined && n.text !== text) n.el.textContent = n.text = text
    return n.el
  }
}

/** Runs tick(ms since the last frame) while the element is on screen, unless paused. */
export function onScreen(el, tick) {
  let last = 0, visible = false, raf = 0
  const loop = now => {
    raf = requestAnimationFrame(loop)
    tick(last ? Math.min(now - last, 100) : 0)
    last = now
  }
  const update = () => {
    const run = visible && !document.hidden
    if (run && !raf) { last = 0; raf = requestAnimationFrame(loop) }
    if (!run && raf) { cancelAnimationFrame(raf); raf = 0 }
  }
  new IntersectionObserver(e => { visible = e[e.length - 1].isIntersecting; update() }, { rootMargin: '-8% 0px' }).observe(el)
  document.addEventListener('visibilitychange', update)
}

/** Plays a scene like a short film: the sentence for this moment stands below the picture, and a row of thin
 * bars shows how far it is. Touching a bar jumps there. Without JavaScript all sentences are simply listed.
 * scene: { layers, marks: [start of each step in ms], end, hold: [best still of each step], draw(pen, t) } */
export class Player {
  constructor(figure, scene) {
    this.scene = scene
    this.pen = new Pen(figure.querySelector('svg'), scene.layers)
    this.steps = [...figure.querySelectorAll('.steps > li')]
    this.playing = !reduced.matches
    this.t = this.playing ? 0 : scene.hold[scene.hold.length - 1]
    figure.classList.add('film')
    const row = document.createElement('div')
    row.className = 'reel'
    const b = this.button = document.createElement('button')
    b.type = 'button'
    b.className = 'play'
    b.addEventListener('click', () => this.play(!this.playing))
    this.bars = this.steps.map((li, i) => {
      const bar = document.createElement('button')
      bar.type = 'button'
      bar.className = 'part'
      bar.setAttribute('aria-label', `Part ${i + 1} of ${this.steps.length}: ${li.textContent}`)
      bar.append(document.createElement('i'))
      bar.addEventListener('click', () => {
        this.t = this.playing ? scene.marks[i] : scene.hold[i]
        this.draw()
      })
      return bar
    })
    row.append(b, ...this.bars)
    figure.querySelector('.steps').before(row)
    this.play(this.playing)
    this.draw()
    onScreen(figure, ms => {
      if (!this.playing) return
      this.t += ms
      if (this.t >= scene.end) this.t = 0
      this.draw()
    })
    reduced.addEventListener('change', () => this.play(!reduced.matches))
  }
  play(on) {
    this.playing = on
    this.button.classList.toggle('on', on)
    this.button.setAttribute('aria-label', (on ? 'Pause' : 'Play') + ' this animation')
  }
  draw() {
    const { marks, end, draw } = this.scene, t = this.t
    this.pen.begin()
    draw(this.pen, t)
    this.pen.end()
    const now = marks.findLastIndex(m => t >= m)
    this.steps.forEach((li, i) => {
      li.classList.toggle('now', i === now)
      const done = i < now ? 1 : i > now ? 0 : this.playing ? clamp((t - marks[i]) / ((marks[i + 1] ?? end) - marks[i])) : 1
      this.bars[i].firstChild.style.transform = `scaleX(${done.toFixed(3)})`
      this.bars[i].setAttribute('aria-current', String(i === now))
    })
  }
}

// ---- Things that look the same in every picture. The gradients #teal and #warm are in index.html. ----

/** Light around a place. */
export const shine = (p, key, x, y, r, opacity = 1, warm = false, layer = 'glow') =>
  opacity > .01 && p.put(layer, key, 'circle', { cx: x, cy: y, r, fill: warm ? 'url(#warm)' : 'url(#teal)', opacity })

/** Somebody's device: a phone for a person, a small board for a machine. warm: how much a message lights it up. */
export function device(p, key, x, y, name, { r = 13, off = false, dim = false, machine = false, note = '', warm = 0, layer = 'nodes' } = {}) {
  const c = (off || dim ? ' dim' : '') + (off ? ' off' : ''), w = machine ? r * 2 : r * 1.56, h = machine ? r * 2 : r * 2.5
  if (!off && !dim) { shine(p, key + '-g', x, y, r * 4.2, .5); shine(p, key + '-w', x, y, r * 5, warm, true) }
  if (machine) p.put(layer, key + '-p', 'path', { class: 'pins' + c, d: [-.5, 0, .5].map(k => `M${x + k * r} ${y - r - 3.5}v${2 * r + 7}M${x - r - 3.5} ${y + k * r}h${2 * r + 7}`).join('') })
  p.put(layer, key, 'rect', { class: 'dev' + c + (warm > .5 ? ' lit' : ''), x: x - w / 2, y: y - h / 2, width: w, height: h, rx: machine ? 4 : r * .42 })
  if (!machine) p.put(layer, key + '-s', 'path', { class: 'ear' + c, d: `M${x - r * .2} ${y - h / 2 + r * .3}h${r * .4}` })
  p.put(layer, key + '-i', 'text', { class: 'initial' + c, x, y: y + r * .36, 'font-size': r * 1.02 }, name[0])
  p.put(layer, key + '-n', 'text', { class: 'name' + c, x, y: y + h / 2 + 14 }, name)
  if (note) p.put(layer, key + '-t', 'text', { class: 'note', x, y: y + h / 2 + 27 }, note)
}

/** A message on its way: the one warm light. Sealed: with a lock, as relays see it. */
export function letter(p, key, x, y, { w = 22, sealed = false, opacity = 1, layer = 'top' } = {}) {
  const h = w * .72
  shine(p, key + '-g', x, y, w * 1.9, opacity, true, layer)
  p.put(layer, key, 'rect', { class: 'letter', x: x - w / 2, y: y - h / 2, width: w, height: h, rx: w * .2, opacity })
  const s = w / 22
  if (sealed) p.put(layer, key + '-l', 'path', { class: 'lock', opacity, 'stroke-width': 1.5 * s, d: `M${x - 3.6 * s} ${y - .6 * s}h${7.2 * s}v${4.6 * s}h${-7.2 * s}zM${x - 2.1 * s} ${y - .8 * s}v${-1.5 * s}a${2.1 * s} ${2.1 * s} 0 0 1 ${4.2 * s} 0v${1.5 * s}` })
  else p.put(layer, key + '-l', 'path', { class: 'ink', opacity, d: `M${x - w * .28} ${y - h * .15}h${w * .56}M${x - w * .28} ${y + h * .17}h${w * .34}` })
}

export const line = (p, key, a, b, cls = 'link', more = {}) =>
  p.put('links', key, 'line', { class: cls, x1: a[0], y1: a[1], x2: b[0], y2: b[1], ...more })

/** What somebody writes or reads. */
export function bubble(p, key, x, y, text, { opacity = 1, side = 1, layer = 'top', w = text.length * 6.1 + 20 } = {}) {
  const l = side > 0 ? x : x - w
  p.put(layer, key, 'rect', { class: 'letter', x: l, y: y - 14, width: w, height: 28, rx: 10, opacity })
  p.put(layer, key + '-x', 'text', { class: 'say', x: l + w / 2, y: y + 4.6, opacity }, text)
}

export const tick = (p, key, x, y, opacity = 1, layer = 'top') => {
  p.put(layer, key, 'circle', { class: 'okay', cx: x, cy: y, r: 7.5, opacity })
  p.put(layer, key + '-c', 'path', { class: 'tick', d: `M${x - 3.4} ${y + .2}l2.5 2.6 4.4-5`, opacity })
}
export const cross = (p, key, x, y, opacity = 1) =>
  p.put('top', key, 'path', { class: 'cross', d: `M${x - 4} ${y - 4}l8 8m0-8l-8 8`, opacity })
