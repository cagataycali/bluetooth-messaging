// "Send one yourself": three real nodes of the library, joined by simulated connections.
import { Messenger, Identity, LoopbackTransport } from './btm.mjs'

const MESSAGE = 4, KEYS = 3 // packet types, see docs/PROTOCOL.md
const hex = (b, sep = '') => [...b].map(x => x.toString(16).padStart(2, '0')).join(sep)
const el = (tag, text, name) => Object.assign(document.createElement(tag), text === undefined ? {} : { textContent: text }, name ? { className: name } : {})

/** Shows what a device receives. One frame is one packet here, because the frames are large. */
class WatchedTransport extends LoopbackTransport {
  constructor(seen) { super({ mtu: 512 }); this.seen = seen }
  start(host) {
    return super.start({ ...host, received: (link, frame) => { this.seen(frame.subarray(1)); host.received(link, frame) } })
  }
}

// Show the text emitted by the receiving device, even when several messages are in flight.
export async function sendThrough(sender, relay, receiver, text) {
  const forwarded = relay.stats.forwarded
  const outgoing = sender.post(receiver.id, text)
  let received
  const accept = ({ detail }) => {
    if (detail.from === sender.id && detail.transfer === outgoing.transfer) received = detail.text
  }
  receiver.addEventListener('message', accept)
  try {
    await outgoing.delivered
    if (received !== text || relay.stats.forwarded <= forwarded) throw new Error('The relay could not be confirmed.')
    return received
  } finally {
    receiver.removeEventListener('message', accept)
  }
}

export async function start(root) {
  const reduced = matchMedia('(prefers-reduced-motion: reduce)')
  const names = {}, side = who => root.querySelector(`[data-who=${who}]`), [left, right] = root.querySelectorAll('.wire i')
  const bench = root.closest('.test-bench')
  const clear = bench.querySelector('.clear')
  let pending = 0
  clear.addEventListener('click', () => {
    for (const list of root.querySelectorAll('ol')) list.replaceChildren()
    for (const form of root.querySelectorAll('form')) form.reset()
    clear.disabled = true
    root.classList.remove('used')
  })
  const add = (who, li) => {
    const list = side(who).querySelector('ol')
    list.append(li)
    while (list.children.length > 7) list.firstChild.remove()
    list.scrollTop = list.scrollHeight
    if (!reduced.matches) li.animate([{ opacity: 0, transform: 'translateY(8px)' }, { opacity: 1, transform: 'none' }], { duration: 260, easing: 'ease-out' })
    return li
  }
  /** The light runs along both connections, slower than in reality. Resolves when it has arrived. */
  async function run(back) {
    if (reduced.matches) return
    for (const i of back ? [right, left] : [left, right]) {
      const along = innerWidth >= 900 ? 'left' : 'top', ways = back ? ['100%', '0%'] : ['0%', '100%']
      await i.animate([{ [along]: ways[0], opacity: 0 }, { opacity: 1, offset: .15 }, { opacity: 1, offset: .85 }, { [along]: ways[1], opacity: 0 }], { duration: 520, easing: 'cubic-bezier(.45,.1,.55,.9)' }).finished
    }
  }

  async function device(name, transport) {
    const mesh = await Messenger.create({ name, transport, identity: await Identity.create() })
    names[mesh.id] = name
    await mesh.start()
    return mesh
  }
  const a = new LoopbackTransport({ mtu: 512 }), c = new LoopbackTransport({ mtu: 512 })
  const b = new WatchedTransport(p => {
    const type = p[0] & 7, from = names[hex(p.subarray(6, 22))], to = names[hex(p.subarray(22, 38))]
    if ((type !== KEYS && type !== MESSAGE) || !from || !to || to === 'Ben' || from === 'Ben') return
    const li = document.createElement('li')
    li.append(el('b', type === KEYS ? `Key message ${p[38]} of 3, ${from} to ${to}` : `From ${from} to ${to}, ${p.length} bytes`), hex(p.subarray(46, 76), ' ') + (p.length > 76 ? ' …' : ''))
    add('ben', li)
  })
  const ada = await device('Ada', a)
  const ben = await device('Ben', b)
  const cem = await device('Cem', c)

  const pair = [['ada', ada, 'cem', cem, false], ['cem', cem, 'ada', ada, true]]
  const ready = new Promise(ok => ada.addEventListener('peerUp', e => e.detail.peer.id === cem.id && ok()))
  ready.then(() => {
    const connection = bench.querySelector('.connection')
    connection.classList.add('connected')
    connection.textContent = '3 virtual phones connected'
  })
  for (const [who, mine, other, theirs, back] of pair) {
    const form = side(who).querySelector('form'), button = form.querySelector('button')
    ready.then(() => { button.disabled = false })
    form.addEventListener('submit', async e => {
      e.preventDefault()
      const text = form.elements.text.value.trim()
      if (!text || button.disabled) return
      form.elements.text.value = ''
      pending++
      clear.disabled = true
      root.classList.add('used')
      const li = el('li', undefined, 'mine'), state = el('small', 'Sending')
      li.append(el('span', text), state)
      add(who, li)
      const from = performance.now(), shown = run(back)
      try {
        const received = await sendThrough(mine, ben, theirs, text)
        const ms = Math.round(performance.now() - from)
        await shown
        const got = el('li', undefined, 'new')
        got.append(el('span', received))
        add(other, got)
        state.textContent = `Delivered after ${ms} ms`
      } catch (error) { state.textContent = error.message }
      finally { clear.disabled = --pending > 0 }
    })
  }
  const radio = { latency: 30, rate: 15000 } // the speed we measured between real devices
  LoopbackTransport.connect(a, b, radio)
  LoopbackTransport.connect(b, c, radio)
}
