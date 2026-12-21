// Colours for code, made while the site is built, so that readers need no script. Small on purpose: comments, strings,
// words of the language, names of types and functions. Unknown languages stay plain.
const escape = s => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c])
const words = s => `\\b(?:${s.trim().split(/\s+/).join('|')})\\b`
const JS = words('async await break case catch class const continue default delete do else export extends false finally for from function if import in instanceof let new null of return static super switch this throw true try typeof undefined var while yield')
const STRING = String.raw`"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'`
const C = words('auto bool break case char const continue default do double else enum extern false float for if inline int long new nullptr NULL return short signed sizeof static struct switch true typedef uint8_t uint16_t uint32_t uint64_t size_t union unsigned void volatile while class public private')
const LANGS = {
  html: [String.raw`<!--[\s\S]*?-->|(?<![:"'\w])//[^\n]*`, STRING + '|`[^`]*`', String.raw`</?[a-zA-Z][\w-]*|/?>(?=\s|$|<|[A-Z])|<!doctype html>|` + JS],
  js: [String.raw`(?<![:"'])//[^\n]*|/\*[\s\S]*?\*/`, STRING + '|`[^`]*`', JS],
  jsx: [String.raw`(?<![:"'])//[^\n]*|/\*[\s\S]*?\*/`, STRING + '|`[^`]*`', String.raw`</?[a-zA-Z][\w.]*(?=[\s>/])|<>|</>|` + JS],
  python: [String.raw`#[^\n]*`, String.raw`[fbr]?"""[\s\S]*?"""|[fbr]?` + STRING.replace('|', '|[fbr]?'), words('and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield match case') + '|@[\\w.]+'],
  swift: [String.raw`//[^\n]*|/\*[\s\S]*?\*/`, STRING, words('actor as associatedtype async await break case catch class continue default defer deinit do else enum extension false for func guard if import in init inout is let nil private protocol public return self static struct switch throw throws true try var where while some any') + '|@\\w+'],
  kotlin: [String.raw`//[^\n]*|/\*[\s\S]*?\*/`, STRING, words('as break by catch class companion const continue data do else false finally for fun if import in interface is it lateinit null object override package private return sealed super suspend this throw true try typealias val var when while') + '|@\\w+'],
  rust: [String.raw`//[^\n]*|/\*[\s\S]*?\*/`, String.raw`b?"(?:\\.|[^"\\])*"`, words('as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while') + String.raw`|#!?\[[^\]]*\]|\w+!(?=[(\[{])`],
  c: [String.raw`//[^\n]*|/\*[\s\S]*?\*/`, STRING + '|<[\\w./]+\\.h>', '^[ \\t]*#\\w+|' + C],
  sh: [String.raw`(?:^|(?<=\s))#[^\n]*`, STRING, String.raw`^[ \t]*(?:\$ )?(?!#)[\w./-]+`],
  json: [String.raw`//[^\n]*`, STRING, words('true false null')],
  xml: [String.raw`<!--[\s\S]*?-->`, STRING, String.raw`</?[\w:.-]+|/?>`],
}
Object.assign(LANGS, { javascript: LANGS.js, mjs: LANGS.js, ts: LANGS.js, typescript: LANGS.js, tsx: LANGS.jsx, cpp: LANGS.c, ino: LANGS.c, arduino: LANGS.c, py: LANGS.python, kt: LANGS.kotlin, kts: LANGS.kotlin, gradle: LANGS.kotlin, bash: LANGS.sh, shell: LANGS.sh, console: LANGS.sh, zsh: LANGS.sh, plist: LANGS.xml, toml: [String.raw`#[^\n]*`, STRING, String.raw`^\s*\[[^\]\n]*\]|^[\w.-]+(?=\s*=)`] })
const NAMES = { html: 'HTML', js: 'JavaScript', mjs: 'JavaScript', javascript: 'JavaScript', jsx: 'React', tsx: 'React', ts: 'TypeScript', typescript: 'TypeScript', python: 'Python', py: 'Python', swift: 'Swift', kotlin: 'Kotlin', kts: 'Gradle', gradle: 'Gradle', rust: 'Rust', c: 'C', cpp: 'Arduino', ino: 'Arduino', arduino: 'Arduino', sh: 'Terminal', bash: 'Terminal', shell: 'Terminal', console: 'Terminal', json: 'JSON', xml: 'XML', plist: 'XML', toml: 'TOML' }

export const nameOf = lang => NAMES[lang] ?? ''
/** Source text to HTML. */
export function paint(code, lang) {
  const rules = LANGS[lang]
  if (!rules) return escape(code)
  const all = new RegExp(`(${rules[0]})|(${rules[1]})|(${rules[2]})|(\\b[A-Z][A-Za-z0-9]*[a-z][A-Za-z0-9]*\\b|\\b[a-z_]\\w*(?=\\())`, 'gm')
  let out = '', at = 0
  for (const m of code.matchAll(all)) {
    const kind = ['c', 's', 'k', 'n'][m.slice(1).findIndex(x => x !== undefined)]
    out += escape(code.slice(at, m.index)) + `<span class="${kind}">${escape(m[0])}</span>`
    at = m.index + m[0].length
  }
  return out + escape(code.slice(at))
}
/** Every line in its own element, for line numbers. Colours that run over several lines are closed and opened again. */
export const lines = html => {
  let open = ''
  return html.split('\n').map(l => {
    const before = open
    for (const m of l.matchAll(/<span class="\w">|<\/span>/g)) open = m[0] === '</span>' ? '' : m[0]
    return `<span class="row">${before}${l}${open ? '</span>' : ''}</span>`
  }).join('\n')
}
