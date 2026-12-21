import { Player, reduced } from './draw.js'
import { SCENES } from './steps.js'

const header = document.querySelector('.top')
const toggle = header.querySelector('.menu-toggle')
const links = [...header.querySelectorAll('.links a[href^="#"]')]
const sections = new Map(links.map(a => [document.querySelector(a.hash), a]))
const currentSection = new IntersectionObserver(entries => {
  for (const { target, isIntersecting } of entries) {
    const link = sections.get(target)
    if (isIntersecting) link.setAttribute('aria-current', 'location')
    else link.removeAttribute('aria-current')
  }
}, { rootMargin: '-20% 0px -75% 0px' })
for (const section of sections.keys()) currentSection.observe(section)
const shadeHeader = () => header.classList.toggle('down', scrollY > 12)
shadeHeader()
addEventListener('scroll', shadeHeader, { passive: true })

function menu(open) {
  header.classList.toggle('open', open)
  toggle.setAttribute('aria-expanded', open)
}
toggle.hidden = false
toggle.addEventListener('click', e => {
  const open = !header.classList.contains('open')
  menu(open)
  if (open && e.detail === 0) header.querySelector('.links a').focus()
})
document.addEventListener('click', e => { if (!toggle.contains(e.target)) menu(false) })
header.addEventListener('keydown', e => {
  if (e.key === 'Escape' && header.classList.contains('open')) { menu(false); toggle.focus() }
})
document.addEventListener('focusin', e => { if (!header.contains(e.target)) menu(false) })
matchMedia('(max-width: 810px)').addEventListener('change', () => menu(false))

// Sample the same curve the visitor sees. Percentage coordinates survive a resize.
const replay = document.querySelector('.replay')
const path = document.querySelector('.arcs path')
const dot = document.querySelector('.traveller')
const message = document.querySelector('.message')
function travel() {
  const length = path.getTotalLength()
  const frames = Array.from({ length: 121 }, (_, i) => {
    const { x, y } = path.getPointAtLength(length * i / 120)
    return { left: x / 10 + '%', top: y / 4 + '%', opacity: Math.min(1, i / 4, (120 - i) / 4) }
  })
  dot.hidden = false
  replay.disabled = true
  const flight = dot.animate(frames, { duration: 2350, easing: 'ease-in-out' })
  flight.onfinish = () => {
    dot.hidden = true
    replay.disabled = false
    if (!reduced.matches) message.animate([{ transform: 'scale(1)' }, { transform: 'scale(1.08)' }, { transform: 'scale(1)' }], { duration: 360 })
  }
}
replay.hidden = reduced.matches
reduced.addEventListener('change', () => { replay.hidden = reduced.matches })
replay.addEventListener('click', travel)
if (!reduced.matches && scrollY === 0 && !location.hash) travel()

// Gallery controls replace the scrollable strip when JavaScript is available.
const gallery = document.querySelector('.gallery')
const screens = [...gallery.querySelectorAll('figure')]
const current = gallery.querySelector('.screen-index')
let screen = 0
function showScreen(step) {
  screen = (screen + step + screens.length) % screens.length
  screens.forEach((f, i) => { f.hidden = i !== screen })
  current.textContent = (screen + 1) + ' / ' + screens.length
  current.setAttribute('aria-label', screens[screen].querySelector('h3').textContent + ', ' + current.textContent)
}
showScreen(0)
gallery.classList.add('slideshow')
gallery.querySelector('.advance').hidden = false
for (const b of gallery.querySelectorAll('button')) b.addEventListener('click', () => showScreen(Number(b.dataset.step)))
gallery.addEventListener('keydown', e => {
  if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
    e.preventDefault()
    showScreen(e.key === 'ArrowRight' ? 1 : -1)
  }
})
let startX
gallery.addEventListener('touchstart', e => { startX = e.touches[0].clientX }, { passive: true })
gallery.addEventListener('touchend', e => {
  const distance = startX - e.changedTouches[0].clientX
  if (Math.abs(distance) > 55) showScreen(Math.sign(distance))
}, { passive: true })

// Both collections are readable in document order without scripting.
function makeTabs(box, label) {
  const panels = [...box.children]
  const list = document.createElement('div')
  list.className = 'tabs'
  list.setAttribute('role', 'tablist')
  list.setAttribute('aria-label', label)
  const tabs = panels.map((p, index) => {
    const b = document.createElement('button')
    b.type = 'button'
    b.id = 'tab-' + p.id
    b.textContent = p.dataset.title || p.querySelector('h3').textContent
    b.setAttribute('role', 'tab')
    b.setAttribute('aria-controls', p.id)
    p.setAttribute('role', 'tabpanel')
    p.setAttribute('aria-labelledby', b.id)
    b.addEventListener('click', () => pick(index, true))
    b.addEventListener('keydown', e => {
      const n = tabs.length
      const next = { ArrowRight: (index + 1) % n, ArrowLeft: (index + n - 1) % n, Home: 0, End: n - 1 }[e.key]
      if (next !== undefined) { e.preventDefault(); pick(next, true) }
    })
    list.append(b)
    return b
  })
  function pick(index, user) {
    tabs.forEach((button, i) => {
      button.setAttribute('aria-selected', i === index)
      button.tabIndex = i === index ? 0 : -1
      panels[i].hidden = i !== index
    })
    if (user) {
      history.replaceState(null, '', '#' + panels[index].id)
      tabs[index].focus({ preventScroll: true })
    }
  }
  box.prepend(list)
  // Native deep links target the panel. Include the heading and any wrapped rows of tabs.
  const heading = box.closest('section').querySelector('.section-head')
  const offset = () => {
    const top = heading.getBoundingClientRect().top
    const panel = panels.find(p => !p.hidden)
    box.style.setProperty('--before-panel', panel.getBoundingClientRect().top - top + 'px')
  }
  const observer = new ResizeObserver(offset)
  observer.observe(heading)
  observer.observe(list)
  offset()
  function fromAddress() {
    const index = panels.findIndex(p => '#' + p.id === location.hash)
    if (index >= 0) {
      pick(index)
      box.closest('section').scrollIntoView({ behavior: 'instant' })
    }
  }
  pick(0)
  fromAddress()
  addEventListener('hashchange', fromAddress)
}

const topics = { seal: 'Encryption', discover: 'Discovery', grow: 'Routing', pieces: 'Files', talk: 'Voice', compass: 'Location', agents: 'Agents' }
for (const f of document.querySelectorAll('.scene')) {
  // Keep the native figure and caption together inside each tab panel.
  const panel = document.createElement('div')
  panel.id = f.dataset.scene
  panel.dataset.title = topics[panel.id]
  f.replaceWith(panel)
  panel.append(f)
  new Player(f, SCENES[panel.id])
}
makeTabs(document.querySelector('.explorer'), 'How it works')
makeTabs(document.querySelector('.langs'), 'Programming language')

for (const pre of document.querySelectorAll('.codes pre')) {
  const holder = document.createElement('div'), b = document.createElement('button')
  holder.className = 'sample'
  pre.replaceWith(holder)
  pre.tabIndex = 0
  b.type = 'button'
  b.className = 'copy'
  b.textContent = 'Copy code'
  b.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText(pre.textContent); b.textContent = 'Copied' } catch { b.textContent = 'Select code to copy' }
    setTimeout(() => (b.textContent = 'Copy code'), 1800)
  })
  holder.append(pre, b)
}

// Defer the GPU scene and the WebAssembly library until their sections approach the viewport.
function whenNear(element, load) {
  const observer = new IntersectionObserver(entries => {
    if (entries.some(e => e.isIntersecting) && element.clientWidth) {
      observer.disconnect()
      load(element)
    }
  }, { rootMargin: '350px' })
  observer.observe(element)
}
whenNear(document.querySelector('.town'), async town => {
  const { startMap } = await import('./map.js')
  // A tab may have changed while the module was loading.
  if (town.hidden) whenNear(town, startMap)
  else startMap(town)
})
whenNear(document.querySelector('.demo'), async demo => {
  try { await (await import('./live.js')).start(demo) } catch (error) {
    console.warn(error)
    demo.closest('.test-bench').textContent = 'The demo needs WebAssembly and a secure connection. Try opening this page over HTTPS in a current browser.'
  }
})
