// Makes the still pictures of the landing page from the running page: what is shown before the scripts start, what
// visitors without JavaScript see, and the preview for links. Needs Google Chrome, and has to run again when the
// night scene or a film has changed:
//
//     node build.mjs && node pictures.mjs && node build.mjs
//     node pictures.mjs --preview   # update only the social card after a site build
import { readFileSync, writeFileSync } from 'node:fs'
import { setTimeout as pause } from 'node:timers/promises'
import { chrome, chromePath } from '../js/test/chrome.mjs'
import { serve } from './serve.mjs'

if (!chromePath) throw new Error('Set CHROME to the path to Google Chrome.')
const browser = await chrome('--hide-scrollbars', '--enable-unsafe-swiftshader')
const server = await serve()
const file = name => new URL(name, import.meta.url)

async function open(width, height, deviceScaleFactor, motion) {
  const page = await browser.open(server.url)
  await page.emulate('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor, mobile: width < 700 })
  await page.emulate('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: motion ? 'no-preference' : 'reduce' }] })
  await page.reload()
  await page.until(`!!document.querySelector('.film')`)
  await page.run('document.fonts.ready.then(() => true)')
  return page
}
const style = (page, css) => page.run(`(() => {
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(${JSON.stringify(css)})
  document.adoptedStyleSheets = [sheet]
})()`)
async function save(page, name, options) {
  const b = Buffer.from((await page.emulate('Page.captureScreenshot', options)).data, 'base64')
  writeFileSync(file(name), b)
  await page.close()
  console.log(name, Math.round(b.length / 1024) + ' KB')
}

async function preview() {
  const page = await open(1200, 630, 1, false)
  await style(page, `
    .links, .github, .actions, .replay { display: none }
    .landscape { min-height: 100vh }
    .headline { padding-block: 116px 0 }
    .headline h1 { font-size: 82px }
    .headline p { max-width: 25.5em; font-size: 21px }
    .top .home { font-size: 24px }
    .top > .wrap { min-height: 100px }
  `)
  await pause(200)
  await save(page, 'preview.jpg', { format: 'jpeg', quality: 89 })
}

async function town(file, w, h, scale, lights) {
  const page = await open(w, h, scale, lights)
  await style(page, `
    .town { position: fixed; inset: 0; z-index: 30; border-radius: 0; margin: 0 }
    .map { height: 100vh }
    ${lights ? '.map svg { visibility: hidden }' : ''}
  `)
  await page.until(`!!document.querySelector('.map canvas')`)
  if (lights) await page.run(`document.querySelector('[data-do=reset]').click()`)
  else await page.until(`/passed the message on/.test(document.querySelector('.status').textContent)`)
  await pause(350)
  await save(page, file, { format: 'webp', quality: lights ? 62 : 66 })
}

async function films() {
  const page = await open(1440, 900, 1, false)
  let html = readFileSync(file('index.html'), 'utf8')
  for (const id of await page.run(`[...document.querySelectorAll('.scene')].map(f => f.dataset.scene)`)) {
    const still = await page.run(`document.querySelector('[data-scene=${id}] svg').innerHTML`)
    html = html.replace(new RegExp(`(<!--still:${id}-->)[^]*?(<!--/still-->)`), (_, a, b) => a + still + b)
  }
  writeFileSync(file('index.html'), html)
}

try {
  await preview()
  if (!process.argv.includes('--preview')) {
    await town('evening.webp', 1440, 900, 1.25, true)
    await town('evening-tall.webp', 390, 844, 2, true)
    await town('night.webp', 1440, 900, 1.25, false)
    await films()
  }
} finally {
  server.close()
  await browser.close()
}
