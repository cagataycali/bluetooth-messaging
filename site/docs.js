// Small helpers for the documents. Every page can be read without them.

// Keep the current link visible inside its own list without changing the reading position.
function reveal(nav, item) {
  if (!item || !nav.clientHeight) return
  if (item.offsetTop < nav.scrollTop || item.offsetTop + item.offsetHeight > nav.scrollTop + nav.clientHeight) {
    nav.scrollTop = item.offsetTop - nav.clientHeight / 2
  }
}
const pages = document.getElementById('pages'), current = pages.querySelector('[aria-current]')
reveal(pages, current)
pages.addEventListener('toggle', () => reveal(pages, current))

// ---- Where am I? The heading at the top of the screen is marked in the list of contents. ----
const toc = document.getElementById('toc'), here = document.querySelector('.here span')
if (toc) {
  const items = [...toc.querySelectorAll('a')].map(a => ({ li: a.parentElement, text: a.textContent, at: document.getElementById(decodeURIComponent(a.hash.slice(1))) })).filter(i => i.at)
  let last = null, waiting = false
  const mark = () => {
    waiting = false
    const end = innerHeight + scrollY > document.documentElement.scrollHeight - 4
    const now = end ? items.at(-1) : items.findLast(i => i.at.getBoundingClientRect().top < 130) ?? null
    if (now === last) return
    last?.li.classList.remove('now')
    last?.li.querySelector('a').removeAttribute('aria-current')
    now?.li.classList.add('now')
    now?.li.querySelector('a').setAttribute('aria-current', 'location')
    last = now
    if (here) here.textContent = now ? now.text : 'On this page'
    if (now && getComputedStyle(toc).position === 'sticky') reveal(toc, now.li)
  }
  addEventListener('scroll', () => { if (!waiting) { waiting = true; requestAnimationFrame(mark) } }, { passive: true })
  toc.addEventListener('click', e => { if (e.target.closest('a') && toc.hidePopover && toc.matches(':popover-open')) toc.hidePopover() })
  toc.addEventListener('toggle', () => reveal(toc, last?.li))
  mark()
}

// ---- Copy code ----
for (const cap of document.querySelectorAll('.sample .cap')) {
  const b = document.createElement('button')
  b.type = 'button'
  b.className = 'copy'
  b.textContent = 'Copy'
  b.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText(cap.nextElementSibling.textContent.trimEnd()); b.textContent = 'Copied' } catch { b.textContent = 'Not allowed here' }
    setTimeout(() => (b.textContent = 'Copy'), 1800)
  })
  cap.append(b)
}

// ---- The films of the landing page, where a document shows one ----
const films = document.querySelectorAll('.scene')
if (films.length) Promise.all([import('./draw.js'), import('./steps.js')]).then(([{ Player }, { SCENES }]) => { for (const f of films) new Player(f, SCENES[f.dataset.scene]) })

// ---- Search. The index is loaded when somebody searches for the first time. ----
const box = document.querySelector('.search'), field = box.querySelector('input'), hits = document.getElementById('hits'), base = new URL('docs/', import.meta.url)
const feedback = document.getElementById('search-status')
let index = null, chosen = -1, loading = false
const plain = s => s.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '')
async function open() {
  if (!box.open) box.showModal()
  field.focus()
  field.select()
  if (index || loading) return
  loading = true
  feedback.textContent = 'Loading search…'
  hits.replaceChildren()
  try {
    const response = await fetch(new URL('search.json', base))
    if (!response.ok) throw new Error('No search index')
    const data = await response.json()
    index = data.map(s => ({ ...s, head: plain(s.h), all: plain(`${s.p} ${s.h} ${s.t}`) }))
    look()
  } catch {
    feedback.textContent = 'Couldn’t load search. You can still browse the docs.'
    const row = document.createElement('li')
    const retry = Object.assign(document.createElement('button'), { type: 'button', className: 'retry', textContent: 'Retry' })
    retry.addEventListener('click', open)
    row.append(retry, Object.assign(document.createElement('a'), { href: './', textContent: 'All documents' }))
    hits.append(row)
  } finally { loading = false }
}
function look() {
  if (!index) return
  feedback.textContent = ''
  const words = plain(field.value).split(/\s+/).filter(Boolean)
  hits.replaceChildren()
  chosen = -1
  if (!words.length) return
  const query = words.join(' ')
  const found = index.filter(s => words.every(w => s.all.includes(w))).map(s => {
    let score = (s.h ? 0 : 2) + (location.pathname.endsWith('/' + s.u.split('#')[0]) ? 3 : 0)
    // A guide named “Python” should outrank a subsection with the same name.
    if (!s.h && plain(s.p) === query) score += 50
    else if (s.head === query) score += 25
    if (words.length > 1 && s.all.includes(query)) score += 12
    for (const w of words) {
      if (s.head === w) score += 12
      if (new RegExp(`(^|\\W)${w.replace(/[^\w]/g, '\\$&')}`).test(s.head)) score += 8
      else if (s.head.includes(w)) score += 4
      if (plain(s.p).includes(w)) score += 3
      score += Math.min(3, s.all.split(w).length - 1) * .5
    }
    return { s, score }
  }).sort((a, b) => b.score - a.score).slice(0, 12)
  if (!found.length) {
    feedback.textContent = 'No matches. Try “first chat”, “Bluetooth” or “Python”.'
    return
  }
  for (const { s } of found) {
    const li = document.createElement('li'), a = document.createElement('a'), text = document.createElement('span')
    a.href = new URL(s.u, base)
    const at = Math.max(0, ...words.map(w => plain(s.t).indexOf(w)).filter(i => i >= 0).slice(0, 1)), from = at > 50 ? s.t.indexOf(' ', at - 45) + 1 : 0
    const end = s.t.length > from + 150 ? Math.max(from + 100, s.t.lastIndexOf(' ', from + 150)) : s.t.length, part = s.t.slice(from, end)
    let rest = (from ? '… ' : '') + part + (end < s.t.length ? ' …' : '')
    for (;;) { // mark the words, always as text and never as HTML
      const next = words.map(w => [plain(rest).indexOf(w), w.length]).filter(x => x[0] >= 0).sort((x, y) => x[0] - y[0])[0]
      if (!next || plain(rest).length !== rest.length) { text.append(rest); break }
      text.append(rest.slice(0, next[0]), Object.assign(document.createElement('mark'), { textContent: rest.slice(next[0], next[0] + next[1]) }))
      rest = rest.slice(next[0] + next[1])
    }
    if (s.h) a.append(Object.assign(document.createElement('small'), { textContent: s.p }))
    a.append(Object.assign(document.createElement('b'), { textContent: s.h || s.p }), text)
    li.append(a)
    hits.append(li)
  }
  choose(0)
}
function choose(i) {
  const all = hits.querySelectorAll('li')
  if (!all.length) return
  all[chosen]?.classList.remove('now')
  chosen = (i + all.length) % all.length
  all[chosen].classList.add('now')
  all[chosen].scrollIntoView({ block: 'nearest', behavior: 'instant' })
}
field.addEventListener('input', look)
field.addEventListener('keydown', e => {
  if (e.isComposing || !index) return
  if (e.key === 'ArrowDown') { e.preventDefault(); choose(chosen + 1) }
  if (e.key === 'ArrowUp') { e.preventDefault(); choose(chosen - 1) }
  if (e.key === 'Enter') { e.preventDefault(); hits.querySelector('.now a')?.click() }
})
hits.addEventListener('click', e => { if (e.target.closest('a')) box.close() })
box.addEventListener('click', e => { if (e.target === box) box.close() })
addEventListener('keydown', e => {
  if ((e.key === 'k' && (e.metaKey || e.ctrlKey)) || (e.key === '/' && !/INPUT|TEXTAREA/.test(e.target.tagName))) { e.preventDefault(); open() }
})
for (const b of document.querySelectorAll('[data-find]')) { b.hidden = false; b.addEventListener('click', open) }
