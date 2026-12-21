"use client";
// React bindings. React itself comes from the app.
import { createContext, createElement, useContext, useEffect, useMemo, useState } from "react";
import { Messenger } from "./btm.mjs";

const Mesh = createContext(null);
const PUBLIC = ["chat/public"];
const EMPTY = { mesh: null, status: "starting", error: null, peers: [], messages: [], otherVersion: null };
const BLANK = { to: null, topic: null, text: null, data: null, blob: null, name: "", mine: false, urgent: false, passedTo: null, progress: null, state: "received" };
// Messengers start and stop one after the other: the next one often needs the identity that the last one still
// uses, for example under StrictMode, which mounts everything twice.
let turn = Promise.resolve();

/** The state with other fields in one message, or the same state if nothing is new: React then renders nothing. */
const change = (state, id, fields) => {
  const at = state.messages.findIndex((m) => m.id === id), old = state.messages[at];
  if (!old || Object.entries(fields).every(([key, value]) => old[key] === value)) return state;
  const messages = [...state.messages];
  messages[at] = { ...old, ...fields };
  return { ...state, messages };
};

const statusOf = (mesh, peers) =>
  mesh.bluetooth !== "on" ? mesh.bluetooth : peers.some((p) => p.hops === 0) ? "connected" : "ready";

/** Runs one messenger for everything inside. Changing `transport` starts a new one; keep the object itself stable. */
export function MeshProvider({ name, transport, topics = PUBLIC, options, children }) {
  const [state, setState] = useState(EMPTY);

  useEffect(() => {
    let mesh, gone = false;
    const set = (change) => gone || setState((s) => ({ ...s, ...(typeof change === "function" ? change(s) : change) }));
    const add = (m) => set((s) => ({ messages: [...s.messages, { ...BLANK, time: Date.now(), ...m }] }));
    turn = turn.then(async () => {
      if (gone) return;
      mesh = await Messenger.create({ ...options, name, ...(transport && { transport }) });
      const refresh = () => {
        const peers = mesh.peers;
        set({ peers, status: statusOf(mesh, peers) });
      };
      for (const type of ["peerUp", "peerUpdated", "peerDown", "secured", "bluetooth"]) mesh.addEventListener(type, refresh);
      mesh.addEventListener("message", ({ detail: { from, transfer, text, data, blob, name } }) =>
        add({ id: `${from} ${transfer}`, from, to: mesh.id, text, data, blob, name }));
      mesh.addEventListener("published", ({ detail: { from, name, topic, text, data, urgent } }) =>
        add({ id: crypto.randomUUID(), from, topic, text, data, name, urgent }));
      mesh.addEventListener("passedOn", ({ detail: { publication, passedTo } }) =>
        gone || setState((s) => change(s, `${mesh.id} p${publication}`, { passedTo })));
      mesh.addEventListener("sending", ({ detail: { transfer, bytes, size } }) =>
        gone || setState((s) => change(s, `${mesh.id} ${transfer}`, { progress: Math.floor((bytes * 100) / size) / 100 })));
      mesh.addEventListener("otherVersion", ({ detail: { version, newer } }) => set({ otherVersion: { version, newer } }));
      await mesh.start();
      set({ mesh });
      refresh();
    }).catch((error) => set({ status: "error", error }));
    return () => {
      gone = true;
      setState(EMPTY);
      turn = turn.then(() => mesh?.close()).catch(() => {});
    };
  }, [transport]);

  const { mesh } = state, wanted = topics.join("\n");
  useEffect(() => {
    if (mesh && mesh.name !== name) mesh.rename(name);
  }, [mesh, name]);
  useEffect(() => {
    if (!mesh || !wanted) return;
    const list = wanted.split("\n");
    for (const t of list) mesh.subscribe(t);
    return () => {
      try {
        for (const t of list) mesh.unsubscribe(t);
      } catch {} // closed already
    };
  }, [mesh, wanted]);

  const value = useMemo(() => {
    const need = () => {
      if (!mesh) throw new Error("the mesh is still starting");
      return mesh;
    };
    const add = (m) => setState((s) => ({ ...s, messages: [...s.messages, { ...BLANK, time: Date.now(), from: mesh.id, mine: true, ...m }] }));
    return {
      ...state,
      /** Call it directly from a click: browsers only show their list of devices then. */
      async connect() {
        setState((s) => ({ ...s, error: null, otherVersion: null }));
        try {
          return await need().connect();
        } catch (error) {
          setState((s) => ({ ...s, error }));
          return null;
        }
      },
      /** Resolves to whether it was delivered. The message is in `messages` right away, with its state. */
      async send(to, content, options) {
        let outgoing;
        try {
          outgoing = need().post(to, content, options);
        } catch (error) {
          setState((s) => ({ ...s, error }));
          return false;
        }
        const id = `${mesh.id} ${outgoing.transfer}`;
        const text = typeof content === "string" ? content : null, blob = content instanceof Blob ? content : null;
        add({ id, to, text, blob, name: blob?.name ?? "", progress: 0, state: "sending" });
        const result = await outgoing.delivered.then(() => "delivered", () => "failed");
        setState((s) => change(s, id, { state: result }));
        return result === "delivered";
      },
      /** The message is in `messages` right away. Its `passedTo` grows when more devices have got it. */
      publish(topic, data, options) {
        try {
          const { publication, passedTo } = need().publish(topic, data, options), text = typeof data === "string" ? data : null;
          add({ id: `${mesh.id} p${publication}`, topic, text, urgent: !!options?.urgent, passedTo, state: "sent" });
        } catch (error) {
          setState((s) => ({ ...s, error }));
        }
      },
    };
  }, [state, mesh]);
  return createElement(Mesh.Provider, { value }, children);
}

export function useMesh() {
  const value = useContext(Mesh);
  if (!value) throw new Error("useMesh needs a MeshProvider around it");
  return value;
}
