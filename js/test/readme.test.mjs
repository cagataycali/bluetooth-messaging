// Runs every block of code in README.md in headless Chrome, and compares the sizes in its table with dist/.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import { gzipSync } from "node:zlib";
import { chrome, chromePath } from "./chrome.mjs";
import { serve } from "./serve.mjs";

const read = (path) => readFile(new URL(path, import.meta.url), "utf8");
const readme = await read("../README.md"), ADDRESS = "https://cagataycali.github.io/bluetooth-messaging/v0.2.0/";
const blocks = [...readme.matchAll(/^```(\w+)\n(.*?)^```$/gms)].map(([, language, code]) => ({ language, code: code.replaceAll(ADDRESS, "/bluetooth-messaging/") }));
const of = (language) => blocks.filter((b) => b.language === language).map((b) => b.code);

const skip = !chromePath && "Chrome is not installed";
const online = !skip && (await fetch("https://esm.sh/react@19.3.1").then((r) => r.ok, () => false));
const empty = "<!doctype html><title>x</title><link rel=icon href=data:,>";
// What the text of the page takes for granted: people nearby, a few elements and the names of the library.
const stage = `import * as btm from "/bluetooth-messaging/btm.mjs";
  const { Messenger, Identity, SimulatedTransport, LoopbackTransport } = btm;
  const { mesh: _, ...names } = btm;
  Object.assign(globalThis, names, { lines: [], log: (text) => lines.push(text), button: document.createElement("button"), cancelButton: document.createElement("button") });
  const device = async (name, options) => Messenger.start({ name, transport: new LoopbackTransport(), identity: await Identity.create(), ...options });
  globalThis.mesh = await device("Ada");
  globalThis.ben = await device("Ben");
  LoopbackTransport.connect(mesh.transport, ben.transport, { latency: 5 });
  while (!mesh.peers.length || !ben.peers.length) await new Promise((ok) => setTimeout(ok, 10));
  globalThis.peer = mesh.peers[0];
  const file = new DataTransfer();
  file.items.add(new File(["x".repeat(50_000)], "list.txt"));
  globalThis.fileInput = { files: file.files };
  globalThis.got = [];
  for (const type of ["message", "published", "position"]) ben.addEventListener(type, (e) => got.push(e.detail));
  ben.subscribe("**");`;

const pages = { "stage.js": stage };
let site, browser;
before(async () => {
  if (skip) return;
  site = await serve({ pages });
  browser = await chrome("--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream", "--autoplay-policy=no-user-gesture-required");
});
after(async () => {
  await browser?.close();
  site?.close();
});

/** A page in which one block has run to its end. `extra` runs in the same module after it. */
async function run(code, extra = "") {
  pages["block.js"] = `import "./stage.js";\n${code}\n${extra}\nglobalThis.finished = true;`;
  pages["block.html"] = `${empty}<body><script type="module" src="block.js"></script>`;
  const page = await browser.open(site.url + "block.html");
  await page.until("globalThis.finished");
  return page;
}
const js = of("js"), tried = new Set();
/** The block that contains this text. */
const block = (text) => {
  const found = js.filter((code) => code.includes(text));
  assert.equal(found.length, 1, text);
  tried.add(found[0]);
  return found[0];
};
/** Runs a block and waits until `expected` is true in the page. */
const works = async (text, expected = "true", { extra, act } = {}) => {
  const page = await run(block(text), extra);
  if (act) await page.run(act);
  await page.until(expected);
  assert.deepEqual(page.problems, [], text);
  await page.close();
};

test("the sizes in the README", async () => {
  for (const name of ["btm.js", "btm.mjs", "react.mjs", "btm.wasm"]) {
    const row = new RegExp(`^\\| \`${name.replace(".", "\\.")}\` \\|.*\\| (\\d+) KB \\|$`, "m").exec(readme);
    const size = gzipSync(await readFile(new URL(`../dist/${name}`, import.meta.url))).length / 1000;
    assert.equal(+row?.[1], Math.round(size), `${name}: ${size} KB`);
  }
});

test("the first page of the README", { skip }, async () => {
  pages["first.html"] = of("html")[0].replace("<title>", "<link rel=icon href=data:,><title>");
  const page = await browser.open(site.url + "first.html"), text = "document.body.innerText";
  for (const line of of("text")[0].trim().split("\n")) await page.until(`${text}.split("\\n").includes(${JSON.stringify(line)})`);
  assert.deepEqual(page.problems, []);
  await page.close();
});

test("the blocks of plain JavaScript in the README", { skip }, async () => {
  const has = (text) => `got.some((e) => e.text === ${JSON.stringify(text)})`;
  await works('import { Messenger } from', "true", { extra: "Messenger.start;" });
  // Headless Chrome has no person who could pick a device, so this one only starts.
  await works("await mesh.connect();", "typeof button.onclick === 'function'");
  await works('(e) => log(e.detail.peer.name)', "true", { extra: "await new Promise((ok) => mesh.addEventListener('peerUp', ok));" });
  pages["loop.js"] = `import "./stage.js";\n(async () => {\n${block("for await")}\nglobalThis.over = true;\n})();`;
  const page = await run('import "./loop.js";');
  await page.run("ben.send(ben.peers[0].id, 'Hi').then(() => ben.close()), 0");
  await page.until("globalThis.over", 60_000);
  await page.close();
  await works("mesh.neighbors(peer.id)", "ben.peers[0].name === 'Ada at the door'");
  await works('await mesh.send(peer.id, "Hello");', `${has("Hello")} && got.some((e) => e.blob?.size === 50_000 && e.name === "list.txt") && got.some((e) => e.data?.length === 3)`);
  await works("cancelButton.onclick", 'got.some((e) => e.blob?.size === 50_000)');
  await works("link.download", `lines.includes("Hi") && document.querySelector("a[download='list.txt']")?.textContent === "list.txt"`,
    { act: "Promise.all([ben.send(ben.peers[0].id, 'Hi'), ben.send(ben.peers[0].id, fileInput.files[0])]).then(() => 1)" });
  await works('mesh.publish("chat/public", "Hello everyone")', `${has("Hello everyone")} && lines.includes("Ben: Hi all")`,
    { act: "ben.publish('chat/public', 'Hi all'), 0" });
  await works("mesh.join(key)", `got.filter((e) => e.text === "We meet at nine" && e.encrypted).length === 1`, // the first one came before Ben had the key
    { extra: "await new Promise((ok) => setTimeout(ok, 200));\nben.join(key);\nmesh.publish('team/plan', 'We meet at nine', { key });" });
  await works("const sent = mesh.publish(", 'lines[0] === "Passed on: 1"');
  await works("parsePlace(", 'got.some((e) => e.text === "geo:41.00824,28.97836;label=Pier")');
  await works("mesh.sendPosition(", 'got.some((e) => e.position?.fix) && lines.some((l) => /^\\d+ m, at \\d+°$/.test(l))',
    { act: `ben.send(ben.peers[0].id, "Hi").then(() => { setInterval(() => ben.sendPosition(ben.peers[0].id, { fix: { latitude: 41.009, longitude: 28.979 } }), 500); })` });
  await works("Identity.fromSeed(seed)", "true", { extra: "if (mesh.id !== id) throw new Error('another ID');" });
  await works("WebBluetoothTransport.support()");
  await works("loss: 0.03", "true", { extra: "if (ada.peer(ben.id).hops !== 1) throw new Error('not through Cleo');" });
  await works('await load("btm.wasm")');
});

test("live voice from the README, with Chrome's simulated microphone", { skip }, async () => {
  const listen = await run(block("new JitterBuffer(3)"), `
    Object.assign(globalThis, { playing, packets: [], meter: speaker.createAnalyser() });
    mesh.addEventListener("stream", (e) => packets.push(e.detail.packet));
    const connect = AudioNode.prototype.connect; // listen to what goes to the speaker
    AudioNode.prototype.connect = function (to, ...rest) {
      if (to === speaker.destination) connect.call(this, meter);
      return connect.call(this, to, ...rest);
    };
    ${block("new AudioEncoder").replace(/^const OPUS.*?^};$/ms, "")}
    await ben.send(ben.peers[0].id, "Hi");
    globalThis.stop = await talk(ben, ben.peers[0].id);`);
  const loud = "(() => { const x = new Float32Array(meter.fftSize); meter.getFloatTimeDomainData(x); return Math.max(...x) > 0.05; })()";
  await listen.until(`packets.length > 20 && ${loud}`);
  await listen.run("stop()");
  await listen.until("[...playing.values()].every((x) => x === null)");
  assert.deepEqual(await listen.run("[packets[0].start, packets.filter((p) => p.end).length, playing.size]"), [true, 3, 1]);
  assert.deepEqual(listen.problems, []);
  await listen.close();
});

test("the blocks of React in the README", { skip: skip || (!online && "esm.sh cannot be reached") }, async () => {
  const map = { react: "https://esm.sh/react@19.3.1", "react/jsx-runtime": "https://esm.sh/react@19.3.1/jsx-runtime", "react-dom/client": "https://esm.sh/react-dom@19.3.1/client?external=react",
    "bluetooth-messaging": "/bluetooth-messaging/btm.mjs", "bluetooth-messaging/react": "/bluetooth-messaging/react.mjs" };
  const expected = [ // what has to be on the page; only the second block chooses simulated people itself
    ["Say hello to Ben", `[...document.querySelectorAll("button")].find((b) => b.textContent === "Say hello to Ben").click()`, "Hello delivered"],
    ["Kitchen sensor"],
    ["Ben wants to send film.mp4 (2 MB).", `[...document.querySelectorAll("button")].find((b) => b.textContent === "Accept").click()`, ""],
  ];
  assert.equal(of("jsx").length, expected.length);
  for (const [i, code] of of("jsx").entries()) {
    const ours = !code.includes("SimulatedTransport");
    pages["app.js"] = `import "./stage.js";
      import { transform } from "https://esm.sh/sucrase@3.35.0";
      import { createElement } from "react";
      import { createRoot } from "react-dom/client";
      const code = transform(${JSON.stringify(code)}, { transforms: ["jsx"], jsxRuntime: "automatic", production: true }).code;
      const { default: App } = await import(URL.createObjectURL(new Blob([code], { type: "text/javascript" })));
      ${ours ? `// Put a transport without radio in the place of real Bluetooth, and connect Ben.
      const ready = Messenger.create;
      Messenger.create = async (options) => {
        const transport = new LoopbackTransport(), m = await ready({ ...options, transport, identity: await Identity.create() }), start = m.start;
        m.start = async () => { await start.call(m); LoopbackTransport.connect(transport, ben.transport); };
        return globalThis.own = m;
      };` : ""}
      createRoot(document.getElementById("root")).render(createElement(App));
      globalThis.finished = true;`;
    pages["app.html"] = `${empty}<script type="importmap">${JSON.stringify({ imports: map })}</script><body><div id="root"></div><script type="module" src="app.js"></script>`;
    const page = await browser.open(site.url + "app.html");
    await page.until("globalThis.finished", 60_000);
    if (i === 2) {
      await page.until("ben.peers.some((p) => p.id === own.id)");
      await page.run("void ben.send(own.id, new File([new Uint8Array(2_000_000)], 'film.mp4', { type: 'video/mp4' })).then(() => (globalThis.arrived = true))");
    }
    const [first, click, then] = expected[i];
    await page.until(`document.body.innerText.includes(${JSON.stringify(first)})`);
    if (click) await page.run(click + ", 0");
    if (then) await page.until(`document.body.innerText.includes(${JSON.stringify(then)})`);
    if (i === 2) await page.until("globalThis.arrived && !document.body.innerText.includes('film')", 30_000);
    assert.deepEqual(page.problems, []);
    await page.close();
  }
});

test("the code of the README fits into the page", () => {
  const long = blocks.flatMap((b) => b.code.split("\n")).filter((line) => line.length > 65 && !line.includes("/bluetooth-messaging/"));
  assert.deepEqual(long, []);
});

test("no block of the README is forgotten", { skip }, () => {
  assert.deepEqual(js.filter((code) => !tried.has(code)), []);
  assert.deepEqual([...new Set(blocks.map((b) => b.language))].sort(), ["html", "js", "jsx", "sh", "text"]);
});
