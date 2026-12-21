import { StrictMode, useState } from "react";
import { createRoot } from "react-dom/client";
import { SimulatedTransport, WebBluetoothTransport } from "bluetooth-messaging";
import { MeshProvider, useMesh } from "bluetooth-messaging/react";

const bluetooth = new WebBluetoothTransport(), simulated = new SimulatedTransport();

function App() {
  const [transport, setTransport] = useState(bluetooth);
  return (
    <MeshProvider name="Web visitor" transport={transport}>
      <h1>Message people nearby, without internet</h1>
      <button onClick={() => setTransport(simulated)}>Try without Bluetooth</button>
      <People />
    </MeshProvider>
  );
}

function People() {
  const { status, error, otherVersion, peers, messages, connect, send } = useMesh();
  return (
    <>
      <button onClick={connect} disabled={!WebBluetoothTransport.support().supported}>Connect to a device</button>
      <p role="status">{error?.message ?? (otherVersion ? "Update Mesh: this page and a device nearby have different versions." : status)}</p>
      <ul>
        {peers.map((p) => (
          <li key={p.id}>{p.name} <button onClick={() => send(p.id, "Hello")}>Say hello</button></li>
        ))}
      </ul>
      <ul aria-live="polite">
        {messages.map((m) => <li key={m.id}>{m.mine ? `You: ${m.text} (${m.state})` : m.text}</li>)}
      </ul>
    </>
  );
}

createRoot(document.getElementById("root")).render(<StrictMode><App /></StrictMode>);
