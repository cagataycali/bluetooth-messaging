// Bluetooth messaging for browsers and Node. Also available as the global BluetoothMessaging of btm.js.
export as namespace BluetoothMessaging;

/** 32 hex digits: a hash of the peer's public keys. Only the holder of the private keys can use it. */
export type PeerID = string;
export type MessageKind = "text" | "image" | "video" | "audio" | "file" | "data";
export type FailureReason = "none" | "rejected" | "cancelled" | "timeout" | "peerRestarted" | "busy" | "unreadable";
export type BluetoothState = "starting" | "on" | "off" | "unsupported";
export type Bytes = Uint8Array | ArrayBuffer | ArrayBufferView;

export interface Peer {
  id: PeerID;
  /** Chosen by the peer. Anyone can use any name: compare IDs to be sure. */
  name: string;
  /** Devices between us and the peer; 0 means direct Bluetooth range. */
  hops: number;
  /** End-to-end encryption with this peer is set up. */
  secure: boolean;
  /** Forwards packets for others. */
  relay: boolean;
  /** Accepts large transfers. */
  media: boolean;
  /** An embedded device that mostly publishes. */
  sensor: boolean;
}

export interface Fix {
  /** WGS 84 degrees. */
  latitude: number;
  longitude: number;
  /** 68% of the time the true position is within this many metres, at most 6553. */
  accuracy?: number;
  /** Seconds since it was measured. */
  age?: number;
}
export interface Position {
  fix?: Fix | null;
  /** How strongly the sender hears the receiver of this message, in dBm. */
  signal?: number | null;
  /** The sender no longer shares its position. */
  stopped?: boolean;
}

/** control: one byte, 1 asks for a key frame. opus: one to three packets of 20 ms, each after its length byte.
 *  h264: a piece of one access unit, Annex B. text: everything typed so far, UTF-8. */
export type Codec = "control" | "opus" | "h264" | "text";
export interface StreamPacket {
  codec: Codec | number;
  /** Random number that the sender picks for each stream. */
  stream: number;
  /** Counts packets from 0 and wraps at 65536. */
  seq: number;
  /** At most 312 bytes. */
  data: Uint8Array;
  start: boolean;
  /** Last packet. Send it three times. */
  end: boolean;
  /** Part of a video key frame. */
  key: boolean;
  /** The frame continues in the next packet. */
  more: boolean;
}
export type StreamPacketInit = Pick<StreamPacket, "codec" | "stream" | "seq"> & { data?: string | Bytes } &
  Partial<Pick<StreamPacket, "start" | "end" | "key" | "more">>;

export interface ReceivedMessage {
  from: PeerID;
  transfer: number;
  kind: MessageKind;
  /** As claimed by the sender. */
  mime: string;
  /** File name chosen by the sender. */
  name: string;
  size: number;
  /** For kind "text", otherwise null. */
  text: string | null;
  /** For kinds "text" and "data" up to 4 MB, otherwise null. */
  data: Uint8Array | null;
  /** Everything else. Its type is the claimed one only for images, audio and video: opening a stranger's HTML from a
   *  blob: address would run it as part of your page. Above 4 MB it lives in the browser's private file system for a
   *  day: copy what you want to keep. */
  blob: Blob | null;
}
export interface Offer {
  from: PeerID;
  transfer: number;
  kind: MessageKind;
  mime: string;
  name: string;
  size: number;
  /** False if it waits for `accept` or `reject`. */
  accepted: boolean;
}

export interface ReceivedPublication {
  from: PeerID;
  /** Empty if we have not met the sender. */
  name: string;
  topic: string;
  data: Uint8Array;
  /** `data` read as UTF-8. */
  text: string;
  encrypted: boolean;
  /** The channel key that opened it: whoever sent it holds this key. */
  key: Uint8Array | null;
  /** A call for help, see `publish`. */
  urgent: boolean;
  /** When it was sent, by the sender's clock, in milliseconds since 1970 but only exact to the second. Null if the
   *  sender has no clock. */
  time: number | null;
}

export interface MeshEventMap {
  bluetooth: { state: BluetoothState };
  peerUp: { peer: Peer };
  /** Its name, distance, neighbours or abilities changed. */
  peerUpdated: { peer: Peer };
  peerDown: { id: PeerID };
  /** End-to-end encryption with this peer is set up. */
  secured: { id: PeerID };
  message: ReceivedMessage;
  /** A larger message begins to arrive. */
  offer: Offer;
  receiving: { from: PeerID; transfer: number; bytes: number; size: number };
  sending: { to: PeerID; transfer: number; bytes: number; size: number };
  /** The recipient's device has received and kept the complete message. */
  delivered: { to: PeerID; transfer: number };
  /** For incoming messages "unreadable" means that this device could not store it, e.g. because the disk is full. */
  failed: { peer: PeerID; transfer: number; outgoing: boolean; reason: FailureReason };
  /** Something was published under a topic that we subscribed to. */
  published: ReceivedPublication;
  /** One more device next to us, `to`, has got a publication of ours. `passedTo` is the new number, see `publish`. */
  passedOn: { publication: number; passedTo: number; to: PeerID };
  datagram: { from: PeerID; data: Uint8Array };
  /** A datagram that is a position. */
  position: { from: PeerID; position: Position };
  /** A datagram that is a packet of a live stream. */
  stream: { from: PeerID; packet: StreamPacket };
  /** How well we hear a directly connected peer, in dBm. Only from transports that can measure it: browsers cannot. */
  signal: { from: PeerID; rssi: number };
  /** A device next to us speaks another version of the protocol: 1 is release 0.1, 2 is release 0.2. Nothing can be
   *  exchanged until one of the two is updated: we, if `newer` is true. */
  otherVersion: { version: number; newer: boolean };
}
export type MeshEvent = { [K in keyof MeshEventMap]: { type: K } & MeshEventMap[K] }[keyof MeshEventMap];

/** The private identity of this device: 32 random bytes from which all keys are derived. */
export class Identity {
  private constructor();
  readonly id: PeerID;
  /** A copy of the secret. Whoever has it can act as this person. */
  readonly seed: Uint8Array;
  static create(): Promise<Identity>;
  static fromSeed(seed: Uint8Array): Promise<Identity>;
  /** The identity kept in this browser's IndexedDB, made on first use. It is stored without encryption. */
  static load(name?: string): Promise<Identity>;
}

export interface MessengerOptions {
  /** Shown to other people, at most 32 bytes. */
  name: string;
  /** Default: a new WebBluetoothTransport. */
  transport?: Transport;
  /** Default: Identity.load(). */
  identity?: Identity;
  /** Pass on packets for others. Default true. */
  relay?: boolean;
  /** Tell others that large transfers are welcome. Default true. */
  media?: boolean;
  /** Default false. */
  sensor?: boolean;
  /** What happens to a private message that gets no answer. False, the default: it is repeated on the usual way and over
   *  one other neighbour, the next one each time. True: over all neighbours at once. That finds a way around broken or
   *  hostile devices more often and sooner, but shows all of them who writes to whom (not what). */
  wide?: boolean;
  /** Bytes. Larger incoming messages wait for `accept`. Default 64 MB. */
  autoAcceptLimit?: number;
  /** Milliseconds without progress before a message fails. Default 120000. */
  transferTimeout?: number;
  /** Milliseconds. Default 30000. */
  announceInterval?: number;
}
export interface SendOptions {
  kind?: MessageKind;
  mime?: string;
  name?: string;
  /** Milliseconds without progress, including the time until the person is in range. */
  timeout?: number;
}
export interface PublishOptions {
  /** A channel key of 32 bytes: only those who joined it can read this. */
  key?: Uint8Array;
  /** For calls for help: it overtakes everything else on its way. 240 bytes always fit. Three can go at once and then
   *  one every 20 seconds; more than that travel like any other. */
  urgent?: boolean;
}
export interface Publication {
  /** The number that `passedOn` events refer to. */
  publication: number;
  /** How many devices next to us have got it so far. They pass it on to the others. */
  passedTo: number;
}
export interface Outgoing {
  /** The number that `sending`, `delivered` and `failed` refer to. */
  transfer: number;
  size: number;
  /** Rejects with TransferFailed. Nobody has to wait for it. */
  delivered: Promise<void>;
}
export interface Stats {
  received: number;
  sent: number;
  /** Packets passed on for others. */
  forwarded: number;
  duplicates: number;
  dropped: number;
  invalid: number;
  framesLost: number;
  retransmits: number;
  handshakes: number;
  links: number;
}

/** Sends messages, files and published data to nearby devices over a Bluetooth mesh. */
export class Messenger extends EventTarget implements AsyncIterable<MeshEvent> {
  private constructor();
  /** Create a messenger and start it. */
  static start(options: MessengerOptions): Promise<Messenger>;
  /** Create a messenger that does nothing yet, e.g. to add listeners first. */
  static create(options: MessengerOptions): Promise<Messenger>;

  readonly id: PeerID;
  readonly name: string;
  readonly bluetooth: BluetoothState;
  readonly transport: Transport;
  /** Everyone reachable, also through other devices. */
  readonly peers: Peer[];
  readonly stats: Stats;

  /** Fails if the same identity is in use in another tab. */
  start(): Promise<void>;
  /** Disconnect. The messenger can be started again. */
  stop(): Promise<void>;
  /** Stop for good: forget the keys, fail what is still being sent and end all event loops. */
  close(): Promise<void>;
  /** Let the person pick a device nearby. Call it directly from a click. Null if the list was closed, or if the
   *  transport connects by itself. */
  connect(): Promise<BluetoothDeviceEntry | null>;

  rename(name: string): void;
  peer(id: PeerID): Peer | undefined;
  /** Who a peer, or this device, is directly connected to. Together with `peers` it is the map of the network. */
  neighbors(of?: PeerID): PeerID[];

  /** Send a message, encrypted end to end. Resolves once the recipient's device has confirmed all of it and rejects
   *  with TransferFailed otherwise. The peer may be out of range: sending starts when it appears. */
  send(to: PeerID, content: string | Blob | Bytes, options?: SendOptions): Promise<void>;
  /** Like `send`, but returns the transfer number at once. */
  post(to: PeerID, content: string | Blob | Bytes, options?: SendOptions): Outgoing;
  accept(offer: Pick<Offer, "from" | "transfer">): void;
  reject(offer: Pick<Offer, "from" | "transfer">): void;
  cancel(peer: PeerID, transfer: number, options?: { outgoing?: boolean }): void;
  /** One small encrypted packet, up to 440 bytes, that is not repeated if it gets lost. Throws MeshError -5 while
   *  encryption is being set up, and -2 if it was not sent because nobody is connected or too much is waiting. With
   *  `bulk` it waits behind everything else, and -2 means that the radio cannot keep up. */
  datagram(to: PeerID, data: string | Bytes, options?: { bulk?: boolean }): void;
  /** Share our position with a peer, encrypted. Repeat it every few seconds: single updates can get lost, and the
   *  first may only set up encryption. */
  sendPosition(to: PeerID, position: Position): void;

  /** Publish up to 320 bytes to everyone in the mesh. Signed; readable by all unless a channel key is given. Nobody
   *  confirms that they have read it. `passedTo` says how many devices next to us have got it. If it is 0, nobody is in
   *  range, or a connection has only just been opened: then it goes out within the next minute and a `passedOn` event
   *  brings the new number. Throws MeshError -2 if too much is waiting. */
  publish(topic: string, data: string | Bytes, options?: PublishOptions): Publication;
  /** Receive publications whose topic matches: `*` stands for one level, `**` for any number. */
  subscribe(pattern: string): void;
  unsubscribe(pattern: string): void;
  /** Read what is published with this key of 32 random bytes. */
  join(key: Uint8Array): void;
  leave(key: Uint8Array): void;

  /** Everything that happens from now on, starting with the peers already known. Ends with `close`. */
  events(): AsyncIterableIterator<MeshEvent>;
  [Symbol.asyncIterator](): AsyncIterableIterator<MeshEvent>;
  /** The listener gets the same object as `events()` in `event.detail`. */
  addEventListener<K extends keyof MeshEventMap>(type: K,
    listener: (this: Messenger, event: CustomEvent<{ type: K } & MeshEventMap[K]>) => unknown,
    options?: boolean | AddEventListenerOptions): void;
  addEventListener(type: string, listener: EventListenerOrEventListenerObject | null, options?: boolean | AddEventListenerOptions): void;
  removeEventListener<K extends keyof MeshEventMap>(type: K,
    listener: (this: Messenger, event: CustomEvent<{ type: K } & MeshEventMap[K]>) => unknown,
    options?: boolean | EventListenerOptions): void;
  removeEventListener(type: string, listener: EventListenerOrEventListenerObject | null, options?: boolean | EventListenerOptions): void;
}

/** Moves frames between devices. Write your own to run the mesh over something else. */
export interface Transport {
  /** True if this side cannot accept connections, only open them. */
  readonly dials?: boolean;
  start(host: TransportHost): void | Promise<void>;
  stop(): void | Promise<void>;
  /** Send as much as the connection takes: call `host.nextFrame(link)` until it returns null. */
  flush(link: number): void;
  /** The mesh does not need this connection, or it is dead. End it and call `host.linkDown`. If only the other side can
   *  do that, do nothing: the link is ignored, and used again if frames still arrive ten seconds later. */
  close?(link: number): void;
  identified?(link: number, peer: PeerID): void;
  connect?(): Promise<BluetoothDeviceEntry | null>;
}
export interface TransportHost {
  id(): PeerID;
  /** Register a connection. `mtu` is the largest frame we can send, 0 if unknown. Returns its number, or null if no
   *  more are possible. */
  linkUp(options: { initiator: boolean; mtu?: number }): number | null;
  linkDown(link: number): void;
  received(link: number, frame: Uint8Array): void;
  nextFrame(link: number): Uint8Array | null;
  /** Whether a peer with this ID, or an ID that starts like this, is connected, not counting the link `except`. */
  isLinked(idOrPrefix: string, except?: number): boolean;
  bluetooth(state: BluetoothState): void;
  signal(link: number, rssi: number): void;
}

export interface BluetoothDeviceEntry {
  id: string;
  name: string;
  state: "connecting" | "connected" | "reconnecting";
  /** Known shortly after connecting. */
  peer: PeerID | null;
}
/** Connects this page to nearby phones and computers with Web Bluetooth: Chrome and Edge on computers and Android.
 *  Browsers only open connections, and only to devices that the person picks. Fires "change" when `devices` changes. */
export class WebBluetoothTransport extends EventTarget implements Transport {
  /** Whether this browser can do it and, if not, what the person can do about that. */
  static support(): { supported: boolean; message: string };
  readonly dials: true;
  readonly devices: BluetoothDeviceEntry[];
  /** Let the person pick a device and connect to it. Call it directly from a click. Null if the list was closed. A
   *  lost connection is opened again for as long as the page is open. */
  connect(): Promise<BluetoothDeviceEntry | null>;
  /** Close the connection to one device, or to all. */
  disconnect(id?: string): void;
  start(host: TransportHost): Promise<void>;
  stop(): void;
  flush(link: number): void;
  close(link: number): void;
  identified(link: number, peer: PeerID): void;
}

export interface LoopbackOptions {
  /** Milliseconds. Default 0. */
  latency?: number;
  /** Bytes per second in each direction. Default: no limit. */
  rate?: number;
  /** Share of frames that get lost, 0 to 1. Default 0. */
  loss?: number;
  /** Called for every frame that is sent, e.g. to draw it. */
  onframe?: (from: LoopbackTransport, to: LoopbackTransport, bytes: number, lost: boolean) => void;
}
/** Connects messengers inside one program, for tests and demos without Bluetooth. */
export class LoopbackTransport implements Transport {
  constructor(options?: { mtu?: number });
  /** Join two started transports, as if their devices came into range. */
  static connect(a: LoopbackTransport, b: LoopbackTransport, options?: LoopbackOptions): { disconnect(): void };
  start(host: TransportHost): void | Promise<void>;
  stop(): void | Promise<void>;
  flush(link: number): void;
  close(link: number): void;
  identified(link: number, peer: PeerID): void;
}
/** Three simulated devices nearby that answer and publish, to try things without Bluetooth. */
export class SimulatedTransport extends LoopbackTransport {
  start(host: TransportHost): Promise<void>;
  stop(): Promise<void>;
}

/** Puts the packets of one stream back in order and absorbs uneven arrival. */
export class JitterBuffer {
  /** depth: packets to collect before playing starts, e.g. 3 for voice packets of 60 ms. */
  constructor(depth?: number);
  push(packet: StreamPacket): void;
  /** Call once per packet duration. "wait": play silence and ask again. "lost": conceal it. "done": it is over. */
  pop(): Pick<StreamPacket, "data" | "start" | "end" | "key" | "more"> | "wait" | "lost" | "done";
  /** Give its memory back. The buffer cannot be used afterwards. */
  free(): void;
}

/** The core refused something. */
export class MeshError extends Error {
  /** -1 invalid argument, -2 too much at once or nobody connected, -3 too big, -4 not found, -5 encryption is being set up. */
  readonly code: number;
}
/** A message did not arrive. */
export class TransferFailed extends Error {
  readonly reason: FailureReason;
}

/** Load the core. Messenger and Identity do it for you; call it yourself to use the functions below before that, or
 *  to load btm.wasm as a separate file. */
export function load(source?: string | URL | BufferSource | WebAssembly.Module): Promise<void>;
/** Whether a subscription covers a topic. */
export function topicMatches(pattern: string, topic: string): boolean;
/** Distance in metres and bearing in degrees clockwise from true north. */
export function direction(from: Fix, to: Fix): { distance: number; bearing: number };
/** Very rough distance in metres for a signal strength in dBm. Walls and bodies change it threefold. */
export function signalDistance(rssi: number): number;
export function encodePosition(position: Position): Uint8Array;
/** Null if it is something else. */
export function decodePosition(data: Uint8Array): Position | null;

export interface Place {
  /** WGS 84 degrees. */
  latitude: number;
  longitude: number;
  /** Metres; null if the sender did not say. */
  accuracy: number | null;
  /** Empty if there is none. */
  label: string;
}
/** The place in a text message that is nothing but a geo: URI. Null for everything else: show that as text. */
export function parsePlace(text: string | null): Place | null;
/** The text to send for a place. The label is cut to 60 bytes. */
export function formatPlace(place: { latitude: number; longitude: number; accuracy?: number | null; label?: string }): string;

/** Make one packet of a live stream, to be sent with `datagram` or `publish`. */
export function encodeStreamPacket(packet: StreamPacketInit): Uint8Array;
/** Null if it is something else. */
export function decodeStreamPacket(data: Uint8Array): StreamPacket | null;
