// Serve the built site under the Pages path for browser tests and artwork captures.
import { readFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { extname } from 'node:path'
import { once } from 'node:events'

const root = new URL('./_out/', import.meta.url)
const base = '/bluetooth-messaging/'
const types = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.svg': 'image/svg+xml', '.jpg': 'image/jpeg', '.woff2': 'font/woff2', '.webp': 'image/webp',
  '.wasm': 'application/wasm', '.json': 'application/json',
}

export async function serve() {
  const server = createServer(async (req, res) => {
    const path = new URL(req.url, 'http://localhost').pathname.replace(/\/$/, '/index.html')
    const file = new URL('./' + path.slice(base.length), root)
    if (!path.startsWith(base) || !file.href.startsWith(root)) return res.writeHead(404).end()
    try {
      const data = await readFile(file)
      res.writeHead(200, { 'content-type': types[extname(path)] ?? 'application/octet-stream' }).end(data)
    } catch { res.writeHead(404).end() }
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  return {
    url: `http://127.0.0.1:${server.address().port}${base}`,
    close() { server.close(); server.closeAllConnections() },
  }
}
