// The same chat as examples/plain, with React. There is no build step, so h("p", null, "Hi") stands for <p>Hi</p>.
import { StrictMode, createElement as h, useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { SimulatedTransport, WebBluetoothTransport, parsePlace } from "bluetooth-messaging";
import { MeshProvider, useMesh } from "bluetooth-messaging/react";

// The transport decides: real Bluetooth, or simulated people. Create it outside of the components.
const bluetooth = new WebBluetoothTransport(), simulated = new SimulatedTransport();

const TOPICS = ["chat/public", "sensors/**"]; // the public room of the apps, and whatever sensors measure

function App() {
  const [name, setName] = useState("Web visitor");
  const [transport, setTransport] = useState(bluetooth);
  return h(MeshProvider, { name, transport, topics: TOPICS },
    h(Chat, { name, setName, isSimulated: transport === simulated, simulate: () => setTransport(simulated) }));
}

function Chat({ name, setName, isSimulated, simulate }) {
  const { status, error, otherVersion, peers, messages: all, connect } = useMesh();
  const [to, setTo] = useState(""); // the ID of the chosen person, or "" for everyone
  const [text, setText] = useState("");
  const messages = all.filter((m) => !m.topic?.startsWith("sensors/"));
  const person = peers.find((p) => p.id === to);
  const { supported, message } = WebBluetoothTransport.support();
  const news = error?.message ?? (otherVersion ? "A device nearby has another version. Reload this page, or update that device."
    : isSimulated ? "Simulated people. Reload the page for Bluetooth." : status === "connected" ? "Connected." : message ||
      "Connect to a device nearby that runs the Mesh app or this library. Nobody around? Three simulated people will answer you.");

  return h("main", { className: peers.length || messages.length ? "app on" : "app" },
    h("header", null,
      h("h1", null, "Message people nearby"),
      h("p", { className: "lead" }, "No internet and no server. Every device passes messages on for the others."),
      h("label", { className: "name" }, "Your name ", h("input", { value: name, maxLength: 32, onChange: (e) => setName(e.target.value) })),
      !isSimulated && h("div", { className: "buttons" },
        h("button", { onClick: connect, disabled: !supported || status === "starting" }, "Connect to a device"),
        h("button", { onClick: simulate, className: "quiet" }, "Try without Bluetooth")),
      h("p", { className: "status", role: "status" }, news),
      h("div", { className: "links" }, h(Code), h("a", { href: "../../" }, "About the project"))),
    h(People, { peers, to: person?.id ?? "", setTo }),
    h("section", { className: "chat", "aria-label": "Messages" }, h(Log, { messages, peers }),
      h(Hint, { person, messages, value: all.findLast((m) => m.from === to && m.topic?.startsWith("sensors/")), suggest: setText }),
      h(Write, { person, text, setText })));
}

function People({ peers, to, setTo }) {
  const distance = ({ hops }) => (hops === 0 ? "Nearby" : hops === 1 ? "Via 1 device" : `Via ${hops} devices`);
  const choice = (id, name, ...where) => h("label", { key: id },
    h("input", { type: "radio", name: "to", checked: id === to, onChange: (e) => { setTo(id); e.target.parentNode.scrollIntoView({ block: "nearest", inline: "center" }); } }), name, h("small", null, ...where));
  return h("fieldset", { className: "people" }, h("legend", null, "Send to"), choice("", "Everyone", "Public room"),
    peers.toSorted((a, b) => a.hops - b.hops).map((p) => choice(p.id, p.name || "Someone", h("span", { className: "way", style: { "--hops": p.hops } }), distance(p))));
}

function Log({ messages, peers }) {
  const end = useRef(null), nameOf = (id) => peers.find((p) => p.id === id)?.name ?? "Someone";
  useEffect(() => { end.current?.scrollIntoView({ block: "end" }); }, [messages.length]);
  const states = { sending: "Sending", delivered: "Delivered", failed: "Not delivered" };
  const stateOf = (m) => (m.state === "sending" && m.progress ? `Sending ${Math.round(m.progress * 100)}%` : states[m.state]);
  return h("ul", { className: "log", "aria-live": "polite" }, messages.map((m, i) =>
    h("li", { key: m.id, className: m.mine ? "mine" : "", ref: i === messages.length - 1 ? end : null },
      h("small", null, m.mine ? "You" : nameOf(m.from), m.topic ? " to everyone" : m.mine && ` to ${nameOf(m.to)}`),
      h("p", null, h(Body, m)),
      // Nobody confirms a publication, but we know how many devices next to us have got it.
      h("small", null, m.passedTo === null ? stateOf(m) : m.passedTo ? `Passed to ${m.passedTo} device${m.passedTo > 1 ? "s" : ""}` : "Nobody in range yet"))));
}

/** What to do while nothing was said yet: to everyone, to a sensor or to a person. */
function Hint({ person, messages, value, suggest }) {
  const { mesh, peers } = useMesh();
  if (messages.some((m) => (person ? !m.topic && (m.from === person.id || m.to === person.id) : m.topic))) return null;
  const { id, hops } = person ?? {}, name = person?.name || "Someone";
  const between = hops === 1 ? peers.filter((p) => p.hops === 0 && mesh.neighbors(id).includes(p.id)) : [];
  const way = hops === 0 ? "Your devices are connected directly. Nobody else can read it."
    : hops > 1 ? `${hops} devices pass it on, and cannot read it.`
    : `${between.length === 1 ? `${between[0].name}'s device` : "Another device"} passes it on, and cannot read it.`;
  const [title, text, ...ideas] =
    !person ? ["Say hello to everyone nearby", "Everybody in the mesh can read it.", "Hello everyone", "Is everybody all right?"]
    : person.sensor ? [`${name} measures`, `It sends its values to everyone. It usually does not answer.\n${value ? `${value.topic}: ${value.text}` : "No value has arrived yet."}`]
    : [`Write to ${name}`, way, `Hello ${name}`, "Where are you?"];
  return h("section", { className: "hint" }, person && h("span", { className: "way", style: { "--hops": hops + 1 } }), h("h2", null, title), h("p", null, text),
    ideas.map((idea) => h("button", { key: idea, className: "quiet", onClick: () => { suggest(idea); document.getElementById("text").focus(); } }, idea)));
}

function Body({ text, blob, name }) {
  const [url, setUrl] = useState();
  useEffect(() => {
    if (!blob) return;
    const address = URL.createObjectURL(blob);
    setUrl(address);
    return () => URL.revokeObjectURL(address);
  }, [blob]);
  if (blob) return blob.type.startsWith("image/") ? url && h("img", { src: url, alt: name, onLoad: (e) => e.target.scrollIntoView({ block: "end" }) }) : h("a", { href: url, download: name }, name || "File");
  const place = parsePlace(text);
  if (!place) return text;
  const { label, latitude, longitude } = place; // nothing is loaded from the map until somebody opens the link
  const map = `https://www.openstreetmap.org/?mlat=${latitude}&mlon=${longitude}#map=17/${latitude}/${longitude}`;
  return h("span", null, label || "A place", " ", h("a", { href: map }, "Open the map"));
}

function Write({ person, text, setText }) {
  const { send, publish } = useMesh();
  const submit = (e) => {
    e.preventDefault();
    if (person) send(person.id, text);
    else publish("chat/public", text);
    setText("");
  };
  const attach = ({ target }) => {
    for (const file of target.files) send(person.id, file);
    target.value = ""; // so that the same file can be chosen again
  };
  return h("form", { className: "write", onSubmit: submit },
    h("label", { className: "attach" }, "File ", h("input", { type: "file", disabled: !person, onChange: attach })),
    h("input", { id: "text", value: text, required: true, maxLength: 320, autoComplete: "off", "aria-label": "Message", placeholder: `Message to ${person?.name ?? "everyone"}`, onChange: (e) => setText(e.target.value) }),
    h("button", null, "Send"));
}

function Code() {
  const dialog = useRef(null), [code, setCode] = useState("");
  const open = async () => {
    dialog.current.showModal();
    setCode(await (await fetch("app.js")).text());
  };
  return h("div", null, h("button", { onClick: open }, "Show the code"),
    h("dialog", { ref: dialog }, h("form", { method: "dialog" }, "The whole program ", h("button", { className: "quiet" }, "Close")), h("pre", null, code)));
}

createRoot(document.getElementById("root")).render(h(StrictMode, null, h(App)));
