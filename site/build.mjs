// Puts the public site together in site/_out: this folder, the JavaScript library, its examples and the documents.
//
//     cd site && npm ci && node build.mjs          then serve site/_out with any web server
//
// It stops when a file is missing, an internal link leads nowhere, or private data got into the pages.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { dirname, join, posix, relative } from 'node:path'
import { fileURLToPath } from 'node:url'
import { Marked } from 'marked'
import { paint, lines, nameOf } from './paint.mjs'

/** Options such as -u must not be torn apart where long commands wrap on phones. */
const whole = html => html.replace(/(^|\s)(--?[a-z][\w-]*)/gi, '$1<span class="opt">$2</span>')

const REPOSITORY = 'https://github.com/cagataycali/bluetooth-messaging'
const APP_STORE = 'https://apps.apple.com/app/mesh-offline-messenger/id6847821756'
const site = dirname(fileURLToPath(import.meta.url)), root = dirname(site), out = join(site, '_out')
const version = /BTM_VERSION "(.+?)"/.exec(readFileSync(join(root, 'core/include/btm.h'), 'utf8'))[1]
const read = f => readFileSync(f, 'utf8')
const write = (f, text) => { mkdirSync(dirname(join(out, f)), { recursive: true }); writeFileSync(join(out, f), text) }
const files = dir => readdirSync(dir, { withFileTypes: true, recursive: true }).filter(f => f.isFile()).map(f => posix.join(relative(dir, f.parentPath ?? f.path), f.name))

rmSync(out, { recursive: true, force: true })
mkdirSync(out)

// ---- This folder ----
cpSync(join(site, 'app'), join(out, 'app'), { recursive: true })
for (const f of readdirSync(site)) if (/\.(html|css|js|svg|png|jpg|webp)$/.test(f) && !['document.html'].includes(f)) cpSync(join(site, f), join(out, f))
cpSync(join(site, 'fonts'), join(out, 'fonts'), { recursive: true })
const plain = s => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&amp;/g, '&')
const painted = html => html.replace(/<pre data-lang="(\w+)"( data-num)?><code>([\s\S]*?)<\/code><\/pre>/g, (_, lang, num, code) => {
  const c = paint(plain(code), lang)
  return `<pre aria-label="${nameOf(lang)}"${num ? ' class="num"' : ''}><code>${num ? lines(c) : c}</code></pre>`
})
const landing = read(join(site, 'index.html'))
const logo = /<a class="home"[^>]*>(<svg[^]*?<\/svg>)/.exec(landing)[1]
write('index.html', painted(landing.replaceAll('{{version}}', version).replaceAll('{{logo}}', logo)))
write('404.html', read(join(site, '404.html')).replace('{{logo}}', logo))

// ---- The library: the newest at the root, and every version in its own folder ----
for (const to of ['', `v${version}`]) cpSync(join(root, 'js/dist'), join(out, to), { recursive: true })
// Pages that load a versioned folder must get the same files for ever. So once a version has a git tag, its folder comes from the tag.
for (const tag of execFileSync('git', ['tag', '--list', 'v[0-9]*'], { cwd: root, encoding: 'utf8' }).split('\n').filter(Boolean)) {
  rmSync(join(out, tag), { recursive: true, force: true })
  mkdirSync(join(out, tag))
  const archive = execFileSync('git', ['archive', tag, 'js/dist'], { cwd: root, maxBuffer: 1e9 })
  execFileSync('tar', ['-x', '--strip-components=2', '-C', join(out, tag)], { input: archive })
}
for (const f of ['btm.js', 'btm.mjs', 'btm.d.ts', 'react.mjs']) if (!existsSync(join(out, f))) throw new Error(`js/dist/${f} is missing: run js/build.py`)
cpSync(join(root, 'js/examples'), join(out, 'examples'), { recursive: true, filter: f => !/node_modules|react-vite|\.DS_Store/.test(f) })

// ---- Documents: the Markdown files of the repository become pages ----
const PAGES = [ // file, address, name in the menu, one line for the list
  ['Start', [
    ['docs/DOWNLOAD.md', 'download', 'Get the app', 'Install Mesh from the App Store or on Android'],
    ['docs/FIRST_CHAT.md', 'first-chat', 'Your first chat', 'Send a private message and check delivery'],
    ['docs/CONCEPTS.md', 'concepts', 'How it works', 'See how phones pass messages along'],
    ['docs/GETTING_STARTED.md', 'getting-started', 'Getting started', 'Build a first app in your language'],
    ['docs/GUIDE.md', 'guide', 'Core concepts', 'Work with peers, topics and streams'],
    ['examples/README.md', 'examples', 'Examples', 'Run a chat, sensor or relay example'],
  ]],
  ['Libraries', [
    ['js/README.md', 'web', 'Web and React', 'One script tag, a module or a hook'],
    ['python/README.md', 'python', 'Python', 'macOS and Linux, and a command line'],
    ['swift/README.md', 'swift', 'Swift', 'iPhone, iPad and Mac'],
    ['android/README.md', 'android', 'Kotlin', 'Android 10 and later'],
    ['rust/README.md', 'rust', 'Rust', 'macOS, Linux and Windows'],
    ['arduino/README.md', 'arduino', 'Arduino', 'Sensors, buttons and small boards'],
    ['core/README.md', 'c', 'C', 'The core itself, for any platform'],
    ['docs/MCP.md', 'mcp', 'MCP server', 'Connect an assistant and test a local relay'],
    ['agents/README.md', 'agents', 'AI agents', 'Connect Strands agents over Bluetooth'],
    ['agents/rust/README.md', 'agents-rust', 'AI agents in Rust', 'Add a mesh tool to a Rust agent'],
  ]],
  ['Reference', [
    ['docs/PROTOCOL.md', 'protocol', 'Protocol', 'What goes over the air, byte by byte'],
    ['docs/SECURITY.md', 'security', 'Security', 'What others can see and do'],
    ['agents/PROTOCOL.md', 'agent-protocol', 'Agent protocol', 'What agents say to each other'],
    ['docs/PROGRAMS.md', 'programs', 'Programs in Mesh', 'Ask a nearby agent and watch its answer arrive'],
    ['docs/APP.md', 'app', 'The Mesh app', 'Explore chat, voice, location and alerts'],
    ['docs/APPLE_WATCH.md', 'apple-watch', 'Apple Watch', 'Reply to private chats through your iPhone'],
  ]],
  ['Project', [
    ['docs/STATUS.md', 'status', 'Test results', 'Compare radio tests and simulations'],
    ['docs/PRIVACY.md', 'privacy', 'Privacy', 'What the Mesh app stores and who sees it'],
    ['docs/TERMS.md', 'terms', 'Terms', 'The rules, blocking and reporting'],
    ['docs/TROUBLESHOOTING.md', 'troubleshooting', 'Troubleshooting', 'Fix discovery and delivery problems'],
    ['CONTRIBUTING.md', 'contributing', 'Contributing', 'Report a device test, run checks or propose a change'],
    ['CHANGELOG.md', 'changes', 'Changes', 'Check releases and migration notes'],
  ]],
].map(([group, list]) => [group, list.filter(([f]) => existsSync(join(root, f))).map(([file, address, name, line]) => ({ file, address, name, line }))])
const pages = PAGES.flatMap(([, list]) => list), addressOf = new Map(pages.map(p => [p.file, p.address + '.html']))
const escape = s => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c])
const textOf = html => plain(html.replace(/<[^>]+>/g, ' ')).replace(/&#39;/g, "'").replace(/\s+/g, ' ').trim()
const ALERTS = {
  note: ['Note', '<circle cx="12" cy="12" r="9"/><path d="M12 11v5m0-8.500v.01"/>'], tip: ['Tip', '<path d="M9 18h6m-5 3h4M12 3a6 6 0 0 1 3.500 10.900c-.6.500-.8 1-.9 1.600H9.400c-.1-.6-.3-1.100-.9-1.600A6 6 0 0 1 12 3z"/>'],
  important: ['Important', '<path d="M12 3 2.500 20h19L12 3zm0 7v4.500m0 2.600v.01"/>'], warning: ['Take care', '<path d="M12 3 2.500 20h19L12 3zm0 7v4.500m0 2.600v.01"/>'], caution: ['Danger', '<circle cx="12" cy="12" r="9"/><path d="M12 7v6m0 3.500v.01"/>'],
}
const drawing = /<svg class="unseen"[^]*?<\/svg>/.exec(landing)[0] // the photo and the glows that the films use
const film = id => /** A film of the landing page, for <!-- film: name --> in a document. */ {
  const m = new RegExp(`<figure class="scene[^"]*" data-scene="${id}">[^]*?</figure>`).exec(landing)
  if (!m) throw new Error(`There is no film ${id}`)
  return m[0].replaceAll('href="docs/', 'href="').replace(/class="scene[^"]*"/, 'class="scene night"') + '\n'
}

function convert({ file }) {
  const toc = [], used = new Map()
  let title = file, films = false, tables = 0
  const md = new Marked({
    gfm: true,
    renderer: {
      heading({ tokens, depth }) {
        const html = this.parser.parseInline(tokens), text = this.parser.parseInline(tokens, this.parser.textRenderer)
        let id = plain(text).toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, '').trim().replace(/\s/g, '-') // the same anchors as on GitHub
        const n = used.get(id) ?? 0
        used.set(id, n + 1)
        if (n) id += '-' + n
        if (depth === 1) { title = plain(text); return `<h1 id="${id}">${html}</h1>\n` }
        if (depth <= 3) toc.push({ id, depth, html: html.replace(/<\/?a[^>]*>/g, '') })
        return `<h${depth} id="${id}">${html}<a class="anchor" href="#${id}" aria-label="Link to this section">#</a></h${depth}>\n`
      },
      link({ href, title: t, tokens }) {
        const to = target(href, file), text = this.parser.parseInline(tokens)
        if (to === '../app/mesh.apk') return `<a class="open" href="${to}" download>${text}</a>`
        if (to === APP_STORE) return `<a class="open" href="${escape(to)}">${text}</a>`
        return `<a href="${escape(to)}"${t ? ` title="${escape(t)}"` : ''}>${text}</a>`
      },
      codespan({ text }) { return `<code${text.length < 24 ? ' class="whole"' : ''}>${escape(text)}</code>` },
      image({ text }) { return `<em>${escape(text)}</em>` }, // pictures of the repository are not copied
      paragraph({ tokens, text }) {
        // App screenshots live in site/app, which is also copied into the published site.
        const items = tokens.filter(t => t.raw.trim())
        if (items.length === 1 && items[0].type === 'image' && /^\.\.\/site\/app\/duo-(chat|network)\.webp$/.test(items[0].href)) {
          const src = '../app/' + posix.basename(items[0].href, '.webp')
          return `<picture class="duo-screen"><source media="(prefers-color-scheme: dark)" srcset="${src}-dark.webp"><img src="${src}.webp" alt="${escape(items[0].text)}" width="1422" height="1000" loading="lazy"></picture>\n`
        }
        if (items.length && items.every(t => t.type === 'image' && /^\.\.\/site\/app\/watch-[a-z]+\.webp$/.test(t.href))) {
          const screens = items.map(t => `<span class="watch-face"><img src="../app/${posix.basename(t.href)}" alt="${escape(t.text)}" width="410" height="502" loading="lazy"></span>`)
          return `<figure class="watch-screens">${screens.join('')}</figure>\n`
        }
        const html = this.parser.parseInline(tokens)
        return text.startsWith('Jump to:') ? `<p class="jump">${(html.match(/<a [^]*?<\/a>/g) ?? []).join('')}</p>\n` : `<p>${html}</p>\n`
      },
      blockquote({ tokens }) {
        const html = this.parser.parse(tokens), m = /^<p>\[!(\w+)\](?:<br>)?\s*(<\/p>\s*)?/.exec(html), kind = m && ALERTS[m[1].toLowerCase()]
        if (!kind) return `<blockquote>${html}</blockquote>\n`
        return `<div class="alert ${m[1].toLowerCase()}" role="note"><p class="alert-title"><svg viewBox="0 0 24 24" aria-hidden="true">${kind[1]}</svg>${kind[0]}</p>${m[2] ? '' : '<p>'}${html.slice(m[0].length)}</div>\n`
      },
      table(token) {
        const heads = token.header.map(c => this.parser.parseInline(c.tokens)), longest = Math.max(...token.rows.map(r => r.reduce((n, c) => n + c.text.length, 0)))
        const stack = heads.length > 2 && longest > 46 || heads.length === 2 && token.rows.some(r => r[0].text.length > 26 && r[1].text.length > 30)
        const rows = token.rows.map(r => `<tr>${r.map((c, i) => `<td${stack && i && heads.length > 2 && textOf(heads[i]) ? ` data-label="${escape(textOf(heads[i]))}"` : ''}${c.text.length < 25 ? ' class="short"' : ''}>${this.parser.parseInline(c.tokens)}</td>`).join('')}</tr>`).join('')
        return `<div class="table${stack ? ' stack' : ''}"${stack ? '' : ` tabindex="0" role="region" aria-label="Table ${++tables}: ${escape(heads.map(textOf).filter(Boolean).join(', '))}"`}><table><thead><tr>${heads.map(h => h ? `<th scope="col">${h}</th>` : '<td></td>').join('')}</tr></thead><tbody>${rows}</tbody></table></div>\n`
      },
      code({ text, lang }) {
        lang = (lang ?? '').split(/\s/)[0].toLowerCase()
        const name = nameOf(lang)
        if (name) return `<div class="sample${name === 'Terminal' ? ' term' : ''}"><div class="cap">${name}</div><pre tabindex="0"><code>${name === 'Terminal' ? whole(paint(text, lang)) : paint(text, lang)}</code></pre></div>\n`
        const wide = Math.max(...text.split('\n').map(l => l.length)), size = [40, 48, 56, 64].find(n => wide <= n)
        return `<div class="sample plain${size ? ` w${size}` : ''}"><pre tabindex="0"><code>${escape(text)}</code></pre></div>\n`
      },
      html({ text }) {
        const m = /^\s*<!--\s*film:\s*(\w+)\s*-->/.exec(text)
        if (m) { films = true; return film(m[1]) }
        return /^\s*<!--/.test(text) ? '' : escape(text)
      },
    },
  })
  // Where a film follows the same thing drawn with letters, the page shows only the film. GitHub shows the letters.
  const body = md.parse(read(join(root, file)).replace(/(<!--\s*film:\s*\w+\s*-->)\s*```text\n[^]*?\n```/g, '$1'))
  return { body, toc, title, films }
}
/** Links between documents lead to their pages; links to other files lead to the repository. */
function target(href, from) {
  const home = 'https://cagataycali.github.io/bluetooth-messaging/'
  if (href.startsWith(home + '#')) return '../' + href.slice(home.length)
  if (href.startsWith(home + 'docs/')) return href.slice((home + 'docs/').length)
  if (href === home + 'app/mesh.apk') return '../app/mesh.apk'
  if (/^(https?:|mailto:|#)/.test(href)) return href
  const [path, anchor] = href.split('#'), full = posix.normalize(posix.join(posix.dirname(from), path)), hash = anchor ? '#' + anchor : ''
  const page = addressOf.get(full) ?? addressOf.get(posix.join(full, 'README.md'))
  if (page) return page + hash
  if (full === 'README.md' && !hash) return '../'
  const source = statSync(join(root, full), { throwIfNoEntry: false })
  if (!source) throw new Error(`${from}: ${href} does not exist`)
  return `${REPOSITORY}/${source.isDirectory() ? 'tree' : 'blob'}/main/${full}${hash}`
}
const frame = read(join(site, 'document.html'))
const menu = current => PAGES.map(([group, list]) => `<h2>${group}</h2><ul>${list.map(p => `<li><a href="${p.address}.html"${p === current ? ' aria-current="page"' : ''}>${escape(p.name)}</a></li>`).join('')}</ul>`).join('')
const page = (file, fields) => {
  const all = { up: '../', version, logo, kind: '', here: '', styles: '', toc: '', tocbutton: '', next: '', ...fields, title: escape(fields.title), description: escape(fields.description) }
  write(file, frame.replace(/\{\{(\w+)\}\}/g, (_, k) => all[k]))
}
const search = []
pages.forEach((p, i) => {
  const { body, toc, title, films } = convert(p), before = pages[i - 1], after = pages[i + 1]
  const list = toc.map(t => `<li${t.depth === 3 ? ' class="sub"' : ''}><a href="#${t.id}">${t.html}</a></li>`).join('')
  page(`docs/${p.address}.html`, {
    title, description: p.line, body: films ? drawing + body : body, pages: menu(p), here: ' aria-current="true"',
    styles: films ? '<link rel="stylesheet" href="../films.css">\n' : '',
    toc: toc.length > 1 ? `<nav id="toc" popover aria-label="On this page"><h2>On this page</h2><ul>${list}</ul></nav>` : '',
    tocbutton: toc.length > 1 ? '<button type="button" class="here" popovertarget="toc"><span>On this page</span><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg></button>' : '',
    next: `<nav class="next" aria-label="More documents">${before ? `<a class="before" href="${before.address}.html"><small>Before</small>${escape(before.name)}</a>` : ''}${after ? `<a class="after" href="${after.address}.html"><small>Next</small>${escape(after.name)}</a>` : ''}</nav>`,
  })
  // One entry for the beginning and one for every section.
  const parts = body.replace(/<figure[^]*?<\/figure>/g, '').replace(/<a class="anchor"[^]*?<\/a>/g, '').split(/(?=<h[1-4] id=")/)
  for (const part of parts) {
    const m = /^<h([1-4]) id="([^"]+)">([^]*?)<\/h\1>/.exec(part)
    if (m) search.push({ p: p.name, u: `${p.address}.html${m[1] === '1' ? '' : '#' + m[2]}`, h: m[1] === '1' ? '' : textOf(m[3]), t: textOf(part.slice(m[0].length)) })
  }
})
write('docs/search.json', JSON.stringify(search))
page('docs/index.html', {
  title: 'Documentation', description: 'Learn how to use Mesh, build a Bluetooth app and understand how messages travel between devices.', kind: 'front', here: ' aria-current="page"', pages: menu(),
  body: `<div class="guide-intro"><h1>Documentation</h1>
    <p>Send <a href="first-chat.html">your first message</a> with Mesh or <a href="getting-started.html">build your own app</a> with the Bluetooth Messaging libraries.</p></div>` +
    PAGES.map(([group, list]) => `<h2>${group}</h2><ul class="cards">${list.map(p => `<li><a href="${p.address}.html"><b>${escape(p.name)}</b><span>${escape(p.line)}</span></a></li>`).join('')}</ul>`).join(''),
})

// ---- Checks ----
const problems = [], all = files(out), html = all.filter(f => f.endsWith('.html'))
const ids = Object.fromEntries(html.map(f => [f, new Set([...read(join(out, f)).matchAll(/\sid="([^"]+)"/g)].map(m => m[1]))]))
for (const f of html) {
  const text = read(join(out, f)).replace(/<(pre|script)\b.*?<\/\1>|<!--.*?-->/gs, m => m.startsWith('<script') ? m.slice(0, m.indexOf('>') + 1) : '')
  for (const [, link] of text.matchAll(/\s(?:href|src)="([^"]*)"/g)) {
    if (/^(https?:|mailto:|data:)/.test(link) || f === '404.html') continue
    const [path, hash] = link.split('#'), to = path ? posix.normalize(posix.join(posix.dirname(f), path)) : f
    const real = to === '.' || to.endsWith('/') ? posix.join(to, 'index.html') : to
    if (!all.includes(real)) problems.push(`${f}: ${link} does not exist`)
    else if (hash && ids[real] && !ids[real].has(hash)) problems.push(`${f}: ${link} has no such section`)
  }
}
for (const f of all.filter(f => /\.(html|css|js|mjs|ts|svg|json|md|jsx|tsx)$/.test(f))) {
  for (const [what, pattern] of [['an e-mail address', /(?<![\w.+-])(?!cagatay\.developer@gmail\.com\b)[\w.+-]+@[\w-]+\.(?!js|mjs|css)[a-z]{2,}/i], ['a local path', /\/(Users|home)\/(?!runner)\w+/]]) {
    const m = pattern.exec(read(join(out, f)))
    if (m) problems.push(`${f}: contains ${what}: ${m[0]}`)
  }
}
if (problems.length) { console.error(problems.join('\n')); process.exit(1) }
console.log(`${all.length} files for version ${version} in ${relative(process.cwd(), out) || out}`)
