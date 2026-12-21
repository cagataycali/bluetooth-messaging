// The library and the examples in headless Chrome, from a static server under a subpath.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import { chrome, chromePath } from "./chrome.mjs";
import { serve } from "./serve.mjs";

const skip = !chromePath && "Chrome is not installed";
let online = false;
for (let i = 0; i < 4 && !online && !skip; i++) online = await fetch("https://esm.sh/react@19.3.1").then((r) => r.ok, () => false);
const pages = { "blank.html": "<!doctype html><title>x</title><link rel=icon href=data:,>" };
let site, browser;
before(async () => {
  if (skip) return;
  const react = await readFile(new URL("../examples/react/index.html", import.meta.url), "utf8");
  // Only the development build of React mounts everything twice under StrictMode and warns about mistakes.
  pages["examples/react/dev.html"] = react.replace("react@19.3.1", "react@19.3.1?dev").replace("?external=react", "?dev&external=react");
  site = await serve({ pages });
  browser = await chrome();
});
after(async () => {
  await browser?.close();
  site?.close();
});
const elsewhere = (page) => page.requests.filter((r) => !r.startsWith(site.url) && !r.startsWith("data:") && !r.startsWith("blob:"));

test("the module in a browser: identity, files on disk, two tabs", { skip }, async () => {
  const page = await browser.open(site.url + "blank.html");
  const start = `(async () => {
    const btm = window.btm = await import("./btm.mjs");
    const { Messenger, LoopbackTransport, Identity } = btm;
    window.a = await Messenger.start({ name: "Ada", transport: new LoopbackTransport() });
    window.b = await Messenger.start({ name: "Ben", transport: new LoopbackTransport(), identity: await Identity.create() });
    LoopbackTransport.connect(a.transport, b.transport);
    return a.id;
  })()`;
  const id = await page.run(start);
  assert.match(id, /^[0-9a-f]{32}$/);
  // 5 MB is above the limit for memory: it goes to the private file system and comes back as a Blob.
  const result = await page.run(`(async () => {
    const part = crypto.getRandomValues(new Uint8Array(50_000)), file = new File(Array(100).fill(part), "film.mp4", { type: "video/mp4" });
    const got = new Promise((ok) => b.addEventListener("message", (e) => ok(e.detail)));
    await a.send(b.id, file);
    const { blob, name } = await got, back = new Uint8Array(await blob.arrayBuffer());
    const root = await navigator.storage.getDirectory(), names = [];
    for await (const n of (await root.getDirectoryHandle("bluetooth-messaging")).keys()) names.push(n);
    return { size: back.length, same: part.every((x, i) => x === back[4_950_000 + i]), type: blob.type, name, files: names.length };
  })()`);
  assert.deepEqual(result, { size: 5_000_000, same: true, type: "video/mp4", name: "film.mp4", files: 1 });
  const full = await page.run(`(async () => {
    FileSystemWritableFileStream.prototype.write = () => Promise.reject(new DOMException("The disk is full", "QuotaExceededError"));
    const reason = new Promise((ok) => b.addEventListener("failed", (e) => ok(e.detail.reason)));
    return [await a.send(b.id, new File([new Uint8Array(5_000_000)], "x")).catch((e) => e.name), await reason];
  })()`);
  assert.deepEqual(full, ["TransferFailed", "unreadable"]); // the sender gets to know

  const second = await browser.open(site.url + "blank.html");
  await assert.rejects(second.run(start), /already in use, probably in another tab/);
  await page.reload(); // frees the identity and keeps it
  assert.equal(await second.run(start), id);
  assert.equal(await page.run(`import("./btm.mjs").then(async ({ load, topicMatches }) => { await load("btm.wasm"); return topicMatches("a/*", "a/b"); })`), true);
  assert.deepEqual([...page.problems, ...second.problems, ...elsewhere(page)], []);
  await page.close();
  await second.close();
});

/** The same walk through both examples. */
async function walk(page) {
  await page.run(`import("/bluetooth-messaging/btm.mjs").then(({ Messenger }) => { // the React example keeps its messenger to itself
    const create = Messenger.create;
    Messenger.create = async (o) => { const m = await create(o); if (o.name === "Web visitor") window.ours = m; return m; };
  })`);
  // React comes from a CDN, which can be slow.
  await page.until(`[...document.querySelectorAll("button")].some((b) => b.textContent === "Try without Bluetooth" && (b.click(), true))`, 60_000);
  const people = `[...document.querySelectorAll(".people label")]`;
  await page.until(`${people}.length === 4`);
  assert.deepEqual(await page.run(`${people}.map((l) => l.innerText.replace(/\\s+/g, " ").trim())`),
    ["Everyone Public room", "Ada Nearby", "Ben Via 1 device", "Kitchen sensor Via 2 devices"]);
  const choose = (name) => page.run(`${people}.find((l) => l.textContent.startsWith("${name}")).querySelector("input").click()`);
  const write = (text) => page.run(`(() => { // like a person: React listens to the event and needs the real setter
    const field = document.querySelector(".write input:not([type=file])");
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(field, ${JSON.stringify(text)});
    field.dispatchEvent(new Event("input", { bubbles: true }));
  })()`).then(() => page.run(`document.querySelector(".write button").click()`));
  /** Waits for a message: who wrote it, its text and its state. */
  const shows = (...lines) => page.until(`[...document.querySelectorAll(".log li")].some((li) =>
    JSON.stringify([...li.children].map((c) => c.textContent).filter(Boolean)) === ${JSON.stringify(JSON.stringify(lines))})`, 30_000);
  assert.equal(await page.run(`document.querySelector("[type=file]").disabled`), true); // the public room is for texts
  const hint = (text) => page.until(`document.querySelector(".hint").textContent.includes(${JSON.stringify(text)})`);
  await hint("Say hello to everyone nearby");
  await choose("Kitchen sensor");
  await hint("sensors/kitchen/temperature: 2"); // a real value, it comes every four seconds
  await choose("Ben");
  await hint("Ada's device passes it on, and cannot read it.");
  await choose("Ada");
  await hint("Your devices are connected directly.");
  await page.run(`[...document.querySelectorAll(".hint button")].find((b) => b.textContent === "Hello Ada").click()`); // fills the field
  await page.until(`document.querySelector("#text").value === "Hello Ada"`);
  await page.run(`document.querySelector(".write button").click()`);
  await shows("You to Ada", "Hello Ada", "Delivered");
  await shows("Ada", "This is Ada. You wrote: Hello Ada");
  await shows("Ada", "Meeting point Open the map");
  assert.equal(await page.run(`document.querySelector(".log a").href`), "https://www.openstreetmap.org/?mlat=41.00824&mlon=28.97836#map=17/41.00824/28.97836");
  await page.run(`(() => {
    const field = document.querySelector("[type=file]"), files = new DataTransfer();
    files.items.add(new File(["x".repeat(20_000)], "list.txt", { type: "text/plain" }));
    field.files = files.files;
    field.dispatchEvent(new Event("change", { bubbles: true }));
  })()`);
  await page.until(`/Sending \\d+%/.test(document.querySelector(".log").innerText)`);
  await shows("You to Ada", "list.txt", "Delivered");
  await choose("Everyone");
  await write("Hello <b>all</b>");
  await shows("You to everyone", "Hello <b>all</b>", "Passed to 1 device");
  await shows("Ben to everyone", "Hello Web visitor, I can read this too.");
  await page.run(`(window.ours ?? mesh).dispatchEvent(new CustomEvent("otherVersion", { detail: { version: 1, newer: false } }))`);
  await page.until(`document.querySelector("[role=status]").textContent.startsWith("A device nearby")`);
  await page.run(`[...document.querySelectorAll("button")].find((b) => b.textContent === "Show the code").click()`);
  await page.until(`document.querySelector("dialog[open] pre").textContent.includes("SimulatedTransport")`);
}

test("the plain example", { skip }, async () => {
  const page = await browser.open(site.url + "examples/plain/");
  await page.emulate("Emulation.setDeviceMetricsOverride", { width: 360, height: 740, deviceScaleFactor: 1, mobile: true });
  await walk(page);
  assert.equal(await page.run(`document.documentElement.scrollWidth`), 360); // nothing sticks out on a phone
  assert.deepEqual([...page.problems, ...elsewhere(page)], []);
  if (process.env.SHOTS) await (await import("node:fs/promises")).writeFile(`${process.env.SHOTS}/plain.png`, await page.screenshot());
  await page.close();
});

for (const file of ["", "dev.html"]) {
  test(`the React example ${file}`, { skip: skip || (!online && "esm.sh cannot be reached") }, async () => {
    const page = await browser.open(`${site.url}examples/react/${file}`);
    await walk(page);
    const held = await page.run(`navigator.locks.query().then((l) => l.held.filter((x) => x.name.startsWith("bluetooth")).length)`);
    assert.equal(held, 4); // us and three simulated devices: the messengers of earlier mounts are gone
    assert.deepEqual([...page.problems, ...elsewhere(page).filter((r) => !r.startsWith("https://esm.sh/"))], []);
    if (process.env.SHOTS) await (await import("node:fs/promises")).writeFile(`${process.env.SHOTS}/react.png`, await page.screenshot());
    await page.close();
  });
}
