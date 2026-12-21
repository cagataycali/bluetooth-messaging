import { Identity, LoopbackTransport, Messenger } from "../dist/btm.mjs";

/** Start messengers joined in a row, a-b-c, and close them when the test ends. */
export async function row(t, names, { link, ...options } = {}) {
  const all = [];
  t.after(() => Promise.all(all.map((m) => m.close())));
  for (const name of names) {
    const transport = new LoopbackTransport();
    all.push(await Messenger.start({ name, transport, identity: await Identity.create(), ...options }));
    if (all.length > 1) LoopbackTransport.connect(all.at(-2).transport, transport, link);
  }
  return all;
}

/** The next event of this type, optionally one that satisfies a test. */
export const next = (mesh, type, test = () => true) => new Promise((ok) => {
  const listen = ({ detail }) => {
    if (!test(detail)) return;
    mesh.removeEventListener(type, listen);
    ok(detail);
  };
  mesh.addEventListener(type, listen);
});

export const random = (n) => {
  const out = new Uint8Array(n);
  for (let i = 0; i < n; i += 65536) crypto.getRandomValues(out.subarray(i, i + 65536));
  return out;
};
export const bytesOf = async (blob) => new Uint8Array(await blob.arrayBuffer());
export const pause = (ms) => new Promise((r) => setTimeout(r, ms));
export const until = async (test, ms = 10_000) => {
  for (const end = Date.now() + ms; !test(); await pause(10)) if (Date.now() > end) throw new Error(`not in time: ${test}`);
};
