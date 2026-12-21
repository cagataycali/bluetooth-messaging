// A small driver for headless Chrome over its debugging protocol, so that the tests need no packages.
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdtemp, rm } from "node:fs/promises";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const chromePath = [process.env.CHROME, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/usr/bin/google-chrome", "/usr/bin/chromium"].find((p) => p && existsSync(p));

export async function chrome(...flags) {
  const profile = await mkdtemp(join(tmpdir(), "btm-chrome-"));
  const child = spawn(chromePath, ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "--no-first-run",
    "--disable-extensions", "--disable-background-networking", "--use-mock-keychain", "--password-store=basic", ...flags, "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  const address = await new Promise((ok, no) => {
    let text = "";
    child.stderr.on("data", (d) => {
      const m = /DevTools listening on (\S+)/.exec((text += d));
      if (m) ok(m[1]);
    });
    child.once("exit", () => no(new Error(text)));
  });
  const socket = new WebSocket(address), waiting = new Map(), sessions = new Map();
  await once(socket, "open");
  let last = 0;
  socket.onmessage = ({ data }) => {
    const m = JSON.parse(data);
    if (!m.id) return sessions.get(m.sessionId)?.(m);
    const { ok, no } = waiting.get(m.id);
    waiting.delete(m.id);
    m.error ? no(new Error(m.error.message)) : ok(m.result);
  };
  const call = (method, params = {}, sessionId) => new Promise((ok, no) => {
    waiting.set(++last, { ok, no });
    socket.send(JSON.stringify({ id: last, method, params, sessionId }));
  });

  return {
    /** Open a page. `problems` collects everything the console complains about, `requests` all addresses. */
    async open(url) {
      const { targetId } = await call("Target.createTarget", { url: "about:blank" });
      const { sessionId } = await call("Target.attachToTarget", { targetId, flatten: true });
      const problems = [], requests = [];
      let loaded;
      sessions.set(sessionId, ({ method, params: p }) => {
        if (method === "Runtime.exceptionThrown") problems.push(p.exceptionDetails.exception?.description ?? p.exceptionDetails.text);
        if (method === "Runtime.consoleAPICalled" && ["error", "warning", "assert"].includes(p.type)) problems.push(p.args.map((a) => a.value ?? a.description).join(" "));
        if (method === "Log.entryAdded" && ["error", "warning"].includes(p.entry.level)) problems.push(`${p.entry.text} ${p.entry.url ?? ""}`);
        if (method === "Network.requestWillBeSent") requests.push(p.request.url);
        if (method === "Page.loadEventFired") loaded?.();
      });
      for (const domain of ["Runtime", "Log", "Network", "Page"]) await call(`${domain}.enable`, {}, sessionId);
      const go = async (method, params) => {
        const done = new Promise((ok) => (loaded = ok));
        await call(method, params, sessionId);
        await done;
      };
      await go("Page.navigate", { url });
      const page = {
        problems, requests,
        reload: () => go("Page.reload"),
        close: () => call("Target.closeTarget", { targetId }),
        /** Run an expression in the page, as if a person had clicked. Waits for promises. */
        async run(expression) {
          const r = await call("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true, userGesture: true }, sessionId);
          if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
          return r.result.value;
        },
        async until(expression, ms = 15_000) {
          for (const end = Date.now() + ms; ; await new Promise((r) => setTimeout(r, 50))) {
            const value = await page.run(expression);
            if (value) return value;
            if (Date.now() > end) throw new Error(`not in time: ${expression}\n${problems.join("\n")}\n${await page.run("document.body.innerText")}`);
          }
        },
        screenshot: async () => Buffer.from((await call("Page.captureScreenshot", {}, sessionId)).data, "base64"),
        emulate: (method, params) => call(method, params, sessionId),
      };
      return page;
    },
    async close() {
      socket.close();
      child.kill();
      await once(child, "exit");
      child.stderr.destroy(); // a helper of Chrome can keep it open for longer, and Node would wait for that
      if (!process.env.BTM_KEEP) await rm(profile, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
    },
  };
}
