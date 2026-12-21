import type { ReactElement, ReactNode } from "react";
import type { BluetoothDeviceEntry, BluetoothState, Bytes, Messenger, MessengerOptions, Peer, PeerID, PublishOptions, SendOptions, Transport } from "./btm.js";

export interface ChatMessage {
  id: string;
  /** Milliseconds since 1970, by our clock. */
  time: number;
  from: PeerID;
  /** Null if it was published to everyone. */
  to: PeerID | null;
  topic: string | null;
  text: string | null;
  data: Uint8Array | null;
  blob: Blob | null;
  /** For messages the file name, for publications the name of the sender. */
  name: string;
  mine: boolean;
  /** A publication that is a call for help. */
  urgent: boolean;
  /** For our own publications: how many devices next to us have got it so far. 0: nobody is in range. Otherwise null. */
  passedTo: number | null;
  /** For our own messages to one person: the share that has arrived, 0 to 1 in steps of 0.01. Otherwise null. */
  progress: number | null;
  /** "received": from somebody else. "sending", "delivered", "failed": our message to one person. "sent": published. */
  state: "received" | "sending" | "delivered" | "failed" | "sent";
}
export interface Mesh {
  /** Null while starting. */
  mesh: Messenger | null;
  /** "ready": running, but not connected to anyone yet. "error": see `error`. */
  status: Exclude<BluetoothState, "on"> | "ready" | "connected" | "error";
  error: Error | null;
  peers: Peer[];
  messages: ChatMessage[];
  /** Set when a device next to us speaks another version of the protocol. Ask the person to update it or, if `newer`
   *  is true, to reload this page. */
  otherVersion: { version: number; newer: boolean } | null;
  /** Call it directly from a click. Problems end up in `error`. */
  connect(): Promise<BluetoothDeviceEntry | null>;
  /** Resolves to whether it was delivered. Never rejects: what could not even be started ends up in `error`. */
  send(to: PeerID, content: string | Blob | Bytes, options?: SendOptions): Promise<boolean>;
  /** Publish to everyone. `passedTo` of the new message says how many devices next to us have got it. Problems end up in
   *  `error`. */
  publish(topic: string, data: string | Bytes, options?: PublishOptions): void;
}
export interface MeshProviderProps {
  name: string;
  /** Default: Web Bluetooth. A different object starts a new messenger, so create it outside of your components or
   *  keep it in state. */
  transport?: Transport;
  /** Topics whose publications appear in `messages`. Default: the public room, "chat/public". */
  topics?: string[];
  /** Read when the messenger starts. */
  options?: Omit<MessengerOptions, "name" | "transport">;
  children?: ReactNode;
}
export function MeshProvider(props: MeshProviderProps): ReactElement;
export function useMesh(): Mesh;
