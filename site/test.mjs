// Run with npm test. Exercise what is actually served, including the bundled WebAssembly library.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { Identity, LoopbackTransport, Messenger } from './_out/btm.mjs'
import { sendThrough } from './_out/live.js'
import { chrome, chromePath } from '../js/test/chrome.mjs'
import { serve } from './serve.mjs'

const file = path => new URL('_out/' + path, import.meta.url)
const read = path => readFileSync(file(path), 'utf8')

async function phones(t) {
  const devices = []
  t.after(async () => { for (const device of devices) await device.close() })
  for (const name of ['Ada', 'Ben', 'Cem']) {
    const transport = new LoopbackTransport({ mtu: 512 })
    devices.push(await Messenger.start({ name, transport, identity: await Identity.create(), transferTimeout: 4000 }))
  }
  const [ada, ben, cem] = devices
  const ready = new Promise(resolve => ada.addEventListener('peerUp', e => e.detail.peer.id === cem.id && resolve()))
  LoopbackTransport.connect(ada.transport, ben.transport)
  LoopbackTransport.connect(ben.transport, cem.transport)
  await ready
  return devices
}

test('the page demo delivers in both directions through the relay', { timeout: 8000 }, async t => {
  const [ada, ben, cem] = await phones(t)
  const prompt = 'Meet by the stage?', reply = 'See you there! 🌲'
  assert.equal(await sendThrough(ada, ben, cem, prompt), prompt)
  assert.equal(await sendThrough(cem, ben, ada, reply), reply)
  assert.deepEqual(await Promise.all(['One', 'Two'].map(text => sendThrough(ada, ben, cem, text))), ['One', 'Two'])
})

test('the demo refuses to display a delivery without a matching receive event', { timeout: 8000 }, async t => {
  const [ada, ben, cem] = await phones(t)
  // Discard the receive event while leaving the sender’s real acknowledgement intact.
  t.mock.method(cem, 'addEventListener', () => {})
  await assert.rejects(sendThrough(ada, ben, cem, 'Test'), /could not be confirmed/)
})

test('the existing Start grid leads to a first chat on one or two phones', () => {
  const front = read('docs/index.html'), guide = read('docs/first-chat.html')
  assert.match(front, /<h2>Start<\/h2><ul class="cards">.*?href="first-chat.html"/)
  assert.match(guide, /href="download.html"/)
  assert.match(guide, /href="\.\.\/#try"/)
  assert.match(read('docs/download.html'), /href="first-chat.html"/)
})

test('Programs covers the phone host, consent, offline replies and on-device playback', () => {
  const programs = read('docs/programs.html')
  assert.match(read('index.html'), /href="docs\/programs.html#ask-a-friends-phone"/)
  assert.match(programs, /href="https:\/\/loopl.dev\/app\/mesh\/"/)
  assert.match(programs, /Allow this device/)
  assert.match(programs, /Choose voice/)
  assert.match(programs, /id="listen-to-an-answer-on-iphone-or-ipad"/)
  assert.match(read('docs/privacy.html'), /installed Apple voice/)
})

test('the Duo examples follow the reader’s appearance on the guides', () => {
  for (const [guide, scene] of [['first-chat', 'network'], ['app', 'chat']]) {
    const html = read('docs/' + guide + '.html')
    const image = 'app/duo-' + scene
    assert.ok(html.includes('media="(prefers-color-scheme: dark)" srcset="../' + image + '-dark.webp"'))
    assert.ok(html.includes('src="../' + image + '.webp" alt="'))
    for (const suffix of ['', '-dark']) {
      assert.equal(readFileSync(file(image + suffix + '.webp')).toString('ascii', 8, 12), 'WEBP')
    }
  }
})

test('the contributor guide links to source files, directories and private reporting', () => {
  const guide = read('docs/contributing.html')
  const repo = 'https://github.com/cagataycali/bluetooth-messaging'
  assert.ok(read('index.html').includes(`href="${repo}"`))
  assert.ok(guide.includes(`href="${repo}/blob/main/js/build.py"`))
  assert.ok(guide.includes(`href="${repo}/tree/main/js/src"`))
  assert.ok(guide.includes('href="security.html#reporting-a-problem"'))
  assert.ok(read('docs/security.html').includes('href="mailto:'))
})

test('Watch setup connects the app, installation, private chats and delivery help', () => {
  const home = read('index.html'), watch = read('docs/apple-watch.html')
  assert.ok(home.includes('href="#apple-watch"'))
  assert.match(home, /id="apple-watch"[\s\S]*?href="docs\/apple-watch\.html"/)
  assert.match(read('docs/download.html'), /id="apple-watch"[\s\S]*?href="apple-watch\.html"/)
  assert.ok(read('docs/first-chat.html').includes('href="apple-watch.html#reply-to-a-message"'))
  assert.ok(watch.includes('href="download.html#iphone"'))
  assert.ok(watch.includes('href="privacy.html#when-you-use-the-apple-watch-app"'))
  assert.ok(watch.includes('href="status.html#apple-watch-simulators"'))
  for (const screen of ['chat', 'confirm', 'queued', 'delivered']) {
    assert.ok(watch.includes(`src="../app/watch-${screen}.webp"`), 'missing Watch screenshot: ' + screen)
  }
  const status = JSON.parse(read('docs/search.json')).find(s => s.u === 'apple-watch.html#did-it-arrive')
  assert.match(status.t, /Saved on iPhone/)
  assert.match(status.t, /Delivered/)
})

test('every guide is linked, searchable and has one current page in navigation', () => {
  const front = read('docs/index.html')
  const entries = JSON.parse(read('docs/search.json'))
  for (const name of readdirSync(file('docs/')).filter(f => f.endsWith('.html') && f !== 'index.html')) {
    const html = read('docs/' + name)
    assert.ok(front.includes('href="' + name + '"'), 'missing from directory: ' + name)
    assert.equal(entries.filter(s => s.u === name).length, 1, 'search entry for ' + name)
    assert.ok(html.includes('href="' + name + '" aria-current="page"'), name)
    assert.equal(html.match(/aria-current="page"/g)?.length, 1)
    for (const s of entries.filter(s => s.u.startsWith(name + '#'))) {
      assert.ok(html.includes('id="' + s.u.split('#')[1] + '"'), 'missing search destination: ' + s.u)
    }
  }
})

test('the Android checksum matches the published file and both platforms have install links', () => {
  const download = read('docs/download.html'), home = read('index.html')
  const appStore = 'href="https://apps.apple.com/app/mesh-offline-messenger/id6847821756"'
  const sha256 = createHash('sha256').update(readFileSync(file('app/mesh.apk'))).digest('hex')
  assert.ok(download.includes(sha256))
  assert.match(download, /href="\.\.\/app\/mesh\.apk" download/)
  assert.ok(download.includes('<a class="open" ' + appStore))
  assert.ok(home.includes(appStore))
  assert.ok(home.includes('<meta name="apple-itunes-app" content="app-id=6847821756">'))
  for (const page of [home, download]) assert.doesNotMatch(page, /testflight\.apple\.com\/join|iPhone beta/)
})

test('the current JavaScript download contains the documented files and installation instructions', () => {
  const archive = fileURLToPath(file('bluetooth-messaging.tgz'))
  const source = name => readFileSync(new URL('../js/' + name, import.meta.url))
  const names = ['LICENSE', 'README.md', 'package.json', ...JSON.parse(source('package.json')).files]
  const entries = execFileSync('tar', ['-tf', archive], { encoding: 'utf8' }).trim().split('\n')
  assert.deepEqual(entries.sort(), names.map(name => 'package/' + name).sort())
  for (const name of names) {
    const packaged = execFileSync('tar', ['-xOf', archive, 'package/' + name])
    assert.ok(packaged.equals(source(name)), `Stale ${name} in the download. Run python3 js/build.py`)
  }
})

// Exercise the interactions in the same headless browser used by the library tests.
test('the built site works on a phone and desktop', { skip: !chromePath && 'Chrome is not installed', timeout: 45000 }, async t => {
  const server = await serve()
  t.after(() => server.close())
  const browser = await chrome('--disable-webgl')
  t.after(() => browser.close())
  const page = await browser.open(server.url)
  const { run, until } = page
  const click = selector => run(`document.querySelector('${selector}').click()`)
  const resize = width => page.emulate('Emulation.setDeviceMetricsOverride', { width, height: 820, deviceScaleFactor: 1, mobile: width < 700 })
  await page.emulate('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] })
  await resize(360)
  await page.reload()
  await run('document.fonts.ready.then(() => true)')
  assert.equal(await run('document.documentElement.scrollWidth'), 360)
  await click('.menu-toggle')
  assert.ok(await run('document.querySelector(".links").offsetWidth > 0'))
  await click('.links a[href="#try"]')
  await until('!!document.querySelector(".connected")')
  assert.equal(await run('document.querySelector(".menu-toggle").ariaExpanded'), 'false')
  await click('[data-who=ada] button')
  await until('!!document.querySelector("[data-who=cem] .new")')
  assert.equal(await run('document.querySelector(".new span").textContent'), await run('document.querySelector("[data-who=ada] input").defaultValue'))
  assert.ok(await run('document.querySelector(".bytes").children.length > 0'))
  await click('.clear')
  assert.equal(await run('document.querySelectorAll(".demo li").length'), 0)
  await click('[data-step="1"]')
  assert.equal(await run('document.querySelector(".gallery figure:not([hidden]) img").getAttribute("src")'), 'app/network.webp')
  for (const screen of ['talk', 'compass', 'program', 'voice']) {
    await click('[data-step="1"]')
    assert.equal(await run('document.querySelector(".gallery figure:not([hidden]) img").getAttribute("src")'), 'app/' + screen + '.webp')
    assert.equal(await run('document.documentElement.scrollWidth'), 360)
  }
  assert.equal(await run('document.querySelector(".gallery figure:not([hidden]) a").getAttribute("href")'), 'docs/programs.html#ask-about-a-photo-or-speak')
  await resize(1280)
  await run('document.querySelector(".town").scrollIntoView({behavior:"instant"})')
  await until('!!document.querySelector(".net [role=button]")')
  await click('#tab-seal')
  assert.ok(await run('document.querySelector("#seal").offsetWidth > 0'))
  await click('#tab-start-mcp')
  assert.ok(await run('document.querySelector("#start-mcp").innerText.includes("./btm mcp --check")'))
  assert.equal(await run('document.querySelector("#start-mcp a").getAttribute("href")'), 'docs/mcp.html')
  await click('#tab-start-python')
  assert.equal(await run('location.hash'), '#start-python')
  await page.reload()
  await until('!!document.querySelector("#start-python .copy")')
  assert.ok(await run('document.querySelector("#start-python").offsetWidth > 0'))
  assert.deepEqual(page.problems, [])
  assert.deepEqual(page.requests.filter(url => !url.startsWith(server.url) && /^https?:/.test(url)), [])

  const docs = await browser.open(server.url + 'docs/')
  await docs.run('document.querySelector("[data-find]").click()')
  await docs.run('const input = document.querySelector(".search input"); input.value = "Python"; input.dispatchEvent(new Event("input"))')
  await docs.until('!!document.querySelector("#hits a")')
  assert.equal(await docs.run('document.querySelector("#hits a").href'), server.url + 'docs/python.html')
  assert.deepEqual(docs.problems, [])

  const guide = await browser.open(server.url + 'docs/app.html')
  await guide.emulate('Emulation.setDeviceMetricsOverride', { width: 360, height: 780, deviceScaleFactor: 1, mobile: true })
  await guide.run('document.querySelector(".duo-screen").scrollIntoView({behavior:"instant"})')
  for (const value of ['dark', 'light']) {
    await guide.emulate('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value }] })
    const expected = value === 'dark' ? 'duo-chat-dark.webp' : 'duo-chat.webp'
    await guide.until(`document.querySelector(".duo-screen img").currentSrc.endsWith("${expected}")`)
    await guide.run('document.querySelector(".duo-screen img").decode().then(() => true)')
    assert.equal(await guide.run('document.querySelector(".duo-screen img").naturalWidth'), 1422)
    assert.equal(await guide.run('document.documentElement.scrollWidth'), 360)
  }
  assert.deepEqual(guide.problems, [])
})
