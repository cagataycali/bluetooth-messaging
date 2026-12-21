// Serves dist/ and examples/ the way the public site does, under a subpath: node test/serve.mjs
import { createReadStream } from "node:fs";
import { stat } from "node:fs/promises";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

// The typeface belongs to the site, which is next to this folder.
const root = fileURLToPath(new URL("..", import.meta.url)), fonts = fileURLToPath(new URL("../../site/fonts/", import.meta.url)), BASE = "/bluetooth-messaging/";
const types = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css", ".wasm": "application/wasm", ".woff2": "font/woff2" };

/** Resolves to the address of the site and a function that stops it. `pages` adds documents by path. */
export async function serve({ port = 0, pages = {} } = {}) {
  const server = createServer(async (request, response) => {
    const path = decodeURIComponent(new URL(request.url, "http://x").pathname).replace(BASE, "");
    if (path in pages) return response.writeHead(200, { "content-type": types[extname(path)] }).end(pages[path]);
    let file = normalize(join(root, path.startsWith("examples/") ? path : path.startsWith("fonts/") ? `../site/${path}` : `dist/${path}`));
    if (file.endsWith("/")) file += "index.html";
    const found = (file.startsWith(root) || file.startsWith(fonts)) && (await stat(file).catch(() => null))?.isFile();
    if (!found) return response.writeHead(404).end();
    response.writeHead(200, { "content-type": types[extname(file)] ?? "application/octet-stream" });
    createReadStream(file).pipe(response);
  });
  const listen = (p) => new Promise((ok, fail) => server.once("error", fail).listen(p, "127.0.0.1", ok));
  await listen(port).catch((e) => (e.code === "EADDRINUSE" ? listen(0) : Promise.reject(e))); // taken: use any free port
  return { url: `http://localhost:${server.address().port}${BASE}`, close: () => (server.close(), server.closeAllConnections()) };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { url } = await serve({ port: 8000 });
  console.log(`${url}examples/plain/\n${url}examples/react/`);
}
