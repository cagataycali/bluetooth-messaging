//! The C core behind a safe interface. All `unsafe` code of this crate is in this file.
//!
//! Why it is sound:
//!
//! - **Memory.** [`Node`] owns two allocations, the C node and [`Hooks`], and frees both only when it is dropped. They
//!   are kept as raw pointers, because C keeps a pointer to the hooks and to itself between calls, which a `Box` would
//!   not allow. Neither pointer leaves this file.
//! - **One caller.** The core has no threads and no global state, so a node may move to another thread (`Send`).
//!   `Node` is not `Sync`, and every method that changes something takes `&mut self`.
//! - **Callbacks** run only inside a call made here, on the same thread. No reference to the hooks exists while the core
//!   runs, so the one a callback makes is the only one. `on_event` may call the core again, which btm.h allows for
//!   `btm_reject` and `btm_cancel`, and lets go of its reference before it does.
//! - **Pointers from C** are valid during a callback only. Everything is copied there, with the length C gives.
//!   The strings are never NULL, and `data` may be NULL only when `len` is 0.
//! - **Layout.** The structs below repeat btm.h. [`Node::new`] compares sizes and offsets with the C compiler's.
//! - **Panics** do not unwind into C: Rust aborts when one would leave an `extern "C"` function. That is wanted for
//!   `random`, as without randomness there is no encryption.
#![allow(unsafe_code)]

use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::fs::File;
use std::mem::{offset_of, size_of};
use std::path::PathBuf;
use std::ptr;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::store::Store;
use crate::types::{Error, Fix, Kind, Options, Peer, PeerId, Position, Publication, Stats};

pub(crate) const MAX_LINKS: usize = 12;
pub(crate) const FRAME_MAX: usize = 512;
const PEERS_MAX: usize = 512;
const NEIGHBORS_MAX: usize = 16;
const URGENT: c_int = 4;

type RawId = [u8; 16];

#[repr(C)]
struct RawNode {
    _private: [u8; 0],
}

#[repr(C)]
struct RawEvent {
    kind_of_event: u32,
    peer: RawId,
    link: i32,
    xfer: u32,
    kind: u8,
    hops: u8,
    reason: u8,
    outgoing: u8,
    accepted: u8,
    encrypted: u8,
    caps: u16,
    size: u64,
    offset: u64,
    data: *const u8,
    len: u32,
    name: *const c_char,
    mime: *const c_char,
    topic: *const c_char,
    channel_key: *const [u8; 32],
    time: u32,
    urgent: u8,
    version: u8,
}

#[repr(C)]
struct RawHost {
    user: *mut c_void,
    random: extern "C" fn(*mut c_void, *mut u8, usize),
    now: extern "C" fn(*mut c_void) -> u32,
    on_event: extern "C" fn(*mut c_void, *const RawEvent),
    read: extern "C" fn(*mut c_void, u32, u64, *mut u8, u32) -> c_int,
}

#[repr(C)]
struct RawConfig {
    host: RawHost,
    seed: [u8; 32],
    name: *const c_char,
    caps: u16,
    ttl: u8,
    announce_ms: u32,
    timeout_ms: u32,
    auto_accept: u32,
    unix_time: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct RawPeer {
    id: RawId,
    sign_key: [u8; 32],
    dh_key: [u8; 32],
    name: [u8; 33],
    caps: u16,
    hops: u8,
    secure: u8,
    age_ms: u32,
}

#[repr(C)]
#[derive(Default)]
struct RawPosition {
    has_position: u8,
    has_signal: u8,
    stop: u8,
    lat: f64,
    lon: f64,
    accuracy_m: f32,
    age_s: u16,
    rssi: i8,
}

unsafe extern "C" {
    fn btm_rs_layout(out: *mut usize);
    fn btm_node_size() -> usize;
    fn btm_init(n: *mut RawNode, c: *const RawConfig) -> c_int;
    fn btm_wipe(n: *mut RawNode);
    fn btm_set_name(n: *mut RawNode, name: *const c_char) -> c_int;
    fn btm_set_wide(n: *mut RawNode, on: c_int);
    fn btm_id_from_seed(seed: *const u8, out: *mut RawId);
    fn btm_link_up(n: *mut RawNode, link: c_int, initiator: c_int, mtu: c_int) -> c_int;
    fn btm_link_down(n: *mut RawNode, link: c_int);
    fn btm_link_rx(n: *mut RawNode, link: c_int, data: *const u8, len: usize);
    fn btm_link_next(n: *mut RawNode, link: c_int, buf: *mut u8) -> usize;
    fn btm_link_pending(n: *const RawNode, link: c_int) -> c_int;
    fn btm_link_peer(n: *const RawNode, link: c_int, out: *mut RawId) -> c_int;
    fn btm_tick(n: *mut RawNode) -> u32;
    #[allow(clippy::too_many_arguments)]
    fn btm_send(
        n: *mut RawNode,
        to: *const RawId,
        kind: c_int,
        mime: *const c_char,
        name: *const c_char,
        data: *const u8,
        size: u64,
        timeout_ms: u32,
        xfer: *mut u32,
    ) -> c_int;
    fn btm_accept(n: *mut RawNode, from: *const RawId, xfer: u32) -> c_int;
    fn btm_reject(n: *mut RawNode, from: *const RawId, xfer: u32) -> c_int;
    fn btm_cancel(n: *mut RawNode, peer: *const RawId, xfer: u32, outgoing: c_int) -> c_int;
    fn btm_datagram(n: *mut RawNode, to: *const RawId, data: *const u8, len: usize, bulk: c_int) -> c_int;
    fn btm_publish_flags(n: *mut RawNode, topic: *const c_char, data: *const u8, len: usize, key: *const u8, flags: c_int) -> c_int;
    fn btm_publication(n: *const RawNode) -> u32;
    fn btm_subscribe(n: *mut RawNode, pattern: *const c_char) -> c_int;
    fn btm_unsubscribe(n: *mut RawNode, pattern: *const c_char) -> c_int;
    fn btm_topic_match(pattern: *const c_char, topic: *const c_char) -> c_int;
    fn btm_add_channel(n: *mut RawNode, key: *const u8) -> c_int;
    fn btm_remove_channel(n: *mut RawNode, key: *const u8) -> c_int;
    fn btm_peers(n: *const RawNode, out: *mut RawPeer, max: c_int) -> c_int;
    fn btm_neighbors(n: *const RawNode, of: *const RawId, out: *mut RawId, max: c_int) -> c_int;
    fn btm_get_stats(n: *const RawNode, out: *mut [u32; 9]);
    fn btm_position_encode(p: *const RawPosition, out: *mut u8);
    fn btm_position_decode(data: *const u8, len: usize, out: *mut RawPosition) -> c_int;
    fn btm_direction(lat1: f64, lon1: f64, lat2: f64, lon2: f64, distance_m: *mut f64, bearing_deg: *mut f64);
}

/// Where the bytes of an outgoing message come from.
#[derive(Debug)]
pub(crate) enum Source {
    Data(Vec<u8>),
    File(File),
}

impl Source {
    fn read(&self, offset: u64, buf: &mut [u8]) -> bool {
        match self {
            Source::Data(d) => {
                let part = usize::try_from(offset).ok().and_then(|o| d.get(o..o.checked_add(buf.len())?));
                part.map(|p| buf.copy_from_slice(p)).is_some()
            }
            #[cfg(unix)]
            Source::File(f) => std::os::unix::fs::FileExt::read_exact_at(f, buf, offset).is_ok(),
            #[cfg(windows)]
            Source::File(f) => {
                let mut got = 0;
                while got < buf.len() {
                    match std::os::windows::fs::FileExt::seek_read(f, &mut buf[got..], offset + got as u64) {
                        Ok(n) if n > 0 => got += n,
                        _ => return false,
                    }
                }
                true
            }
        }
    }
}

/// What the callbacks work with.
struct Hooks {
    node: *mut RawNode,
    events: Vec<CoreEvent>,
    sources: HashMap<u32, Source>,
    store: Store,
}

/// An event of the core, copied. `what` is a `btm_event_type`, one of the constants in [`ev`].
pub(crate) struct CoreEvent {
    pub what: u32,
    pub peer: PeerId,
    pub link: usize,
    pub transfer: u32,
    pub kind: Kind,
    pub hops: u8,
    pub reason: u8,
    pub outgoing: bool,
    pub accepted: bool,
    pub caps: u16,
    pub size: u64,
    pub offset: u64,
    pub data: Vec<u8>,
    /// Set by the store, as everything in a received file.
    pub file: Option<PathBuf>,
    /// The store could not keep it, so the sender was told that it did not arrive.
    pub refused: bool,
    pub name: String,
    pub mime: String,
    pub topic: String,
    pub channel: Option<[u8; 32]>,
    /// Seconds since 1970, or 0.
    pub time: u32,
    pub urgent: bool,
    pub version: u8,
}

pub(crate) mod ev {
    pub const PEER_UP: u32 = 1;
    pub const PEER_UPDATE: u32 = 2;
    pub const PEER_DOWN: u32 = 3;
    pub const SESSION: u32 = 4;
    pub const MESSAGE: u32 = 5;
    pub const OFFER: u32 = 6;
    pub const CHUNK: u32 = 7;
    pub const RECEIVED: u32 = 8;
    pub const PROGRESS: u32 = 9;
    pub const DELIVERED: u32 = 10;
    pub const FAILED: u32 = 11;
    pub const PUBLISH: u32 = 12;
    pub const DATAGRAM: u32 = 13;
    pub const LINK_CLOSE: u32 = 15;
    pub const LINK_VERSION: u32 = 16;
    pub const PASSED: u32 = 17;
}

extern "C" fn on_random(_: *mut c_void, buf: *mut u8, len: usize) {
    // SAFETY: the core passes a buffer of len bytes.
    let buf = unsafe { std::slice::from_raw_parts_mut(buf, len) };
    getrandom::fill(buf).expect("the system has no secure random numbers");
}

extern "C" fn on_now(_: *mut c_void) -> u32 {
    milliseconds() as u32 // wraps, as the core expects
}

/// From a clock that goes on while the device sleeps, so that the core notices the pause. `Instant` stands still then, on
/// macOS and Linux.
#[cfg(unix)]
fn milliseconds() -> u64 {
    #[cfg(target_vendor = "apple")]
    const CLOCK: libc::clockid_t = libc::CLOCK_MONOTONIC_RAW;
    #[cfg(any(target_os = "linux", target_os = "android"))]
    const CLOCK: libc::clockid_t = libc::CLOCK_BOOTTIME;
    #[cfg(not(any(target_vendor = "apple", target_os = "linux", target_os = "android")))]
    const CLOCK: libc::clockid_t = libc::CLOCK_MONOTONIC;
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: it only writes to t.
    let result = unsafe { libc::clock_gettime(CLOCK, &mut t) };
    assert_eq!(result, 0, "the system has no such clock");
    t.tv_sec as u64 * 1000 + t.tv_nsec as u64 / 1_000_000
}

/// On Windows `Instant` goes on.
#[cfg(not(unix))]
fn milliseconds() -> u64 {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START.get_or_init(std::time::Instant::now).elapsed().as_millis() as u64
}

extern "C" fn on_read(user: *mut c_void, transfer: u32, offset: u64, buf: *mut u8, len: u32) -> c_int {
    // SAFETY: user is the Hooks of the node that is running, see the top of the file, and buf has room for len bytes.
    let (hooks, buf) = unsafe { (&*user.cast::<Hooks>(), std::slice::from_raw_parts_mut(buf, len as usize)) };
    if hooks.sources.get(&transfer).is_some_and(|s| s.read(offset, buf)) { 0 } else { -1 }
}

extern "C" fn on_event(user: *mut c_void, event: *const RawEvent) {
    let hooks = user.cast::<Hooks>();
    // SAFETY: event and what it points to are valid until we return.
    let (raw, mut event) = unsafe { (&*event, copy(&*event)) };
    // SAFETY: as in on_read, and the reference ends with this statement.
    if unsafe { (*hooks).store.take(&mut event) }.is_err() {
        // Most likely the disk is full. The core confirms a message only after we return, so the sender learns it.
        event.refused = true;
        // SAFETY: the node is the one that is calling us, and btm.h allows these two here.
        unsafe {
            match event.what {
                ev::MESSAGE | ev::OFFER => btm_reject((*hooks).node, &raw.peer, raw.xfer),
                _ => btm_cancel((*hooks).node, &raw.peer, raw.xfer, 0),
            };
            (*hooks).store.forget(&event.peer, event.transfer);
        }
    }
    // SAFETY: as above.
    unsafe { (*hooks).events.push(event) }
}

/// # Safety
/// The pointers in e have to be valid, as they are during on_event.
unsafe fn copy(e: &RawEvent) -> CoreEvent {
    // SAFETY: C strings, never NULL, and len bytes or the 32 of a key.
    unsafe {
        let text = |s: *const c_char| CStr::from_ptr(s).to_string_lossy().into_owned();
        CoreEvent {
            what: e.kind_of_event,
            peer: PeerId(e.peer),
            link: e.link as usize,
            transfer: e.xfer,
            kind: Kind::from_raw(e.kind),
            hops: e.hops,
            reason: e.reason,
            outgoing: e.outgoing != 0,
            accepted: e.accepted != 0,
            caps: e.caps,
            size: e.size,
            offset: e.offset,
            data: if e.len == 0 { Vec::new() } else { std::slice::from_raw_parts(e.data, e.len as usize).to_vec() },
            file: None,
            refused: false,
            name: text(e.name),
            mime: text(e.mime),
            topic: text(e.topic),
            channel: e.channel_key.as_ref().copied(),
            time: e.time,
            urgent: e.urgent != 0,
            version: e.version,
        }
    }
}

pub(crate) struct Node {
    raw: *mut RawNode,
    memory: *mut [u64], // what raw points to; u64 for the alignment of 8 that the core asks for
    hooks: *mut Hooks,
}

// SAFETY: see "One caller" at the top.
unsafe impl Send for Node {}

impl Node {
    pub fn new(seed: &[u8; 32], name: &str, options: &Options) -> Result<Node, Error> {
        check_layout();
        let name = c_string(name)?;
        // SAFETY: a plain getter.
        let words = unsafe { btm_node_size() }.div_ceil(8);
        let memory = Box::into_raw(vec![0u64; words].into_boxed_slice());
        let raw = memory.cast();
        let hooks = Hooks { node: raw, events: Vec::new(), sources: HashMap::new(), store: Store::new(options.downloads.clone()) };
        let hooks = Box::into_raw(Box::new(hooks));
        let node = Node { raw, memory, hooks }; // from here on Drop cleans up
        // Others tell our packets from recordings by the time. The core ignores it if this computer does not know it.
        let time = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs();
        let millis = |d: Duration| u32::try_from(d.as_millis()).unwrap_or(u32::MAX);
        let mut config = RawConfig {
            host: RawHost { user: hooks.cast(), random: on_random, now: on_now, on_event, read: on_read },
            seed: *seed,
            name: name.as_ptr(),
            caps: u16::from(options.relay) | u16::from(options.media) << 1 | u16::from(options.sensor) << 2 | u16::from(options.dials) << 3,
            ttl: 0, // the core knows best
            announce_ms: millis(options.announce_every),
            timeout_ms: millis(options.timeout),
            auto_accept: options.auto_accept,
            unix_time: u32::try_from(time).unwrap_or(0),
        };
        // SAFETY: the memory has the size the core asked for; config and name live until the call returns, and the core
        // copies both.
        let result = check(unsafe { btm_init(node.raw, &config) });
        // SAFETY: an ordinary write to our own field. Volatile, so that the compiler does not leave out the erasing.
        unsafe { ptr::write_volatile(&mut config.seed, [0; 32]) };
        result?;
        unsafe { btm_set_wide(node.raw, options.wide.into()) };
        Ok(node)
    }

    /// Everything that happened since the last call.
    pub fn take_events(&mut self) -> Vec<CoreEvent> {
        std::mem::take(&mut self.hooks_mut().events)
    }
    /// The transfer ended: let go of its data.
    pub fn release(&mut self, transfer: u32) {
        self.hooks_mut().sources.remove(&transfer);
    }
    pub fn store(&mut self) -> &mut Store {
        &mut self.hooks_mut().store
    }
    fn hooks_mut(&mut self) -> &mut Hooks {
        // SAFETY: we own the hooks, and the borrow of self keeps the core from running meanwhile.
        unsafe { &mut *self.hooks }
    }

    // SAFETY of all calls below: raw is an initialised node that nobody else uses (&mut self, or &self where the core
    // takes a const node), the pointers are valid for the call, and the core copies what it wants to keep.

    pub fn set_name(&mut self, name: &str) -> Result<(), Error> {
        let name = c_string(name)?;
        check(unsafe { btm_set_name(self.raw, name.as_ptr()) })
    }
    pub fn link_up(&mut self, link: usize, initiator: bool, mtu: usize) -> Result<(), Error> {
        check(unsafe { btm_link_up(self.raw, link as c_int, initiator.into(), mtu.min(FRAME_MAX) as c_int) })
    }
    pub fn link_down(&mut self, link: usize) {
        unsafe { btm_link_down(self.raw, link as c_int) }
    }
    pub fn link_received(&mut self, link: usize, frame: &[u8]) {
        unsafe { btm_link_rx(self.raw, link as c_int, frame.as_ptr(), frame.len()) }
    }
    pub fn link_next(&mut self, link: usize) -> Option<Vec<u8>> {
        let mut frame = [0; FRAME_MAX]; // the size that the core requires
        let n = unsafe { btm_link_next(self.raw, link as c_int, frame.as_mut_ptr()) };
        (n > 0).then(|| frame[..n].to_vec())
    }
    pub fn link_pending(&self, link: usize) -> bool {
        unsafe { btm_link_pending(self.raw, link as c_int) != 0 }
    }
    pub fn link_peer(&self, link: usize) -> Option<PeerId> {
        let mut id = [0; 16];
        (unsafe { btm_link_peer(self.raw, link as c_int, &mut id) } == 0).then_some(PeerId(id))
    }
    /// Runs timers. Returns when to call it again.
    pub fn tick(&mut self) -> Duration {
        Duration::from_millis(unsafe { btm_tick(self.raw) }.into())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn send(
        &mut self,
        to: &PeerId,
        kind: Kind,
        mime: &str,
        name: &str,
        source: Source,
        size: u64,
        timeout: Duration,
    ) -> Result<u32, Error> {
        let (mime, name, mut transfer) = (c_string(mime)?, c_string(name)?, 0);
        let timeout = u32::try_from(timeout.as_millis()).unwrap_or(u32::MAX);
        // With data = NULL the core asks on_read for the bytes, never before this call has returned.
        check(unsafe {
            btm_send(self.raw, &to.0, kind as c_int, mime.as_ptr(), name.as_ptr(), ptr::null(), size, timeout, &mut transfer)
        })?;
        self.hooks_mut().sources.insert(transfer, source);
        Ok(transfer)
    }
    pub fn accept(&mut self, from: &PeerId, transfer: u32) -> Result<(), Error> {
        check(unsafe { btm_accept(self.raw, &from.0, transfer) })
    }
    pub fn reject(&mut self, from: &PeerId, transfer: u32) -> Result<(), Error> {
        check(unsafe { btm_reject(self.raw, &from.0, transfer) })
    }
    pub fn cancel(&mut self, peer: &PeerId, transfer: u32, outgoing: bool) -> Result<(), Error> {
        check(unsafe { btm_cancel(self.raw, &peer.0, transfer, outgoing.into()) })
    }
    pub fn datagram(&mut self, to: &PeerId, data: &[u8], bulk: bool) -> Result<(), Error> {
        check(unsafe { btm_datagram(self.raw, &to.0, data.as_ptr(), data.len(), bulk.into()) })
    }
    pub fn publish(&mut self, topic: &str, data: &[u8], key: Option<&[u8; 32]>, urgent: bool) -> Result<Publication, Error> {
        let (topic, key) = (c_string(topic)?, key.map_or(ptr::null(), |k| k.as_ptr()));
        let flags = if urgent { URGENT } else { 0 };
        let dropped = self.stats().dropped;
        let sent = unsafe { btm_publish_flags(self.raw, topic.as_ptr(), data.as_ptr(), data.len(), key, flags) };
        check(sent.min(0))?;
        if sent == 0 && !urgent && self.stats().dropped != dropped {
            return Err(Error::Full); // there are neighbours, but no room in any queue; an urgent one waits for room
        }
        Ok(Publication { number: unsafe { btm_publication(self.raw) }, passed_to: sent as usize })
    }
    pub fn subscribe(&mut self, pattern: &str) -> Result<(), Error> {
        let pattern = c_string(pattern)?;
        check(unsafe { btm_subscribe(self.raw, pattern.as_ptr()) })
    }
    pub fn unsubscribe(&mut self, pattern: &str) -> Result<(), Error> {
        let pattern = c_string(pattern)?;
        check(unsafe { btm_unsubscribe(self.raw, pattern.as_ptr()) })
    }
    pub fn add_channel(&mut self, key: &[u8; 32]) -> Result<(), Error> {
        check(unsafe { btm_add_channel(self.raw, key.as_ptr()) })
    }
    pub fn remove_channel(&mut self, key: &[u8; 32]) -> Result<(), Error> {
        check(unsafe { btm_remove_channel(self.raw, key.as_ptr()) })
    }

    pub fn peers(&self) -> Vec<Peer> {
        let empty = RawPeer { id: [0; 16], sign_key: [0; 32], dh_key: [0; 32], name: [0; 33], caps: 0, hops: 0, secure: 0, age_ms: 0 };
        let mut peers = vec![empty; PEERS_MAX];
        let n = unsafe { btm_peers(self.raw, peers.as_mut_ptr(), PEERS_MAX as c_int) };
        let name = |p: &RawPeer| String::from_utf8_lossy(p.name.split(|b| *b == 0).next().unwrap_or(&[])).into_owned();
        peers[..n.max(0) as usize].iter().map(|p| Peer::new(PeerId(p.id), name(p), p.hops, p.caps)).collect()
    }
    /// Who a peer, or with None this device, is directly connected to.
    pub fn neighbors(&self, of: Option<&PeerId>) -> Vec<PeerId> {
        let mut ids = [[0; 16]; NEIGHBORS_MAX];
        let of = of.map_or(ptr::null(), |id| &raw const id.0);
        let n = unsafe { btm_neighbors(self.raw, of, ids.as_mut_ptr(), NEIGHBORS_MAX as c_int) };
        ids[..n.max(0) as usize].iter().map(|id| PeerId(*id)).collect()
    }
    pub fn stats(&self) -> Stats {
        let mut s = [0; 9];
        unsafe { btm_get_stats(self.raw, &mut s) };
        let [received, sent, forwarded, duplicates, dropped, invalid, frames_lost, retransmits, handshakes] = s;
        Stats { received, sent, forwarded, duplicates, dropped, invalid, frames_lost, retransmits, handshakes, links: 0 }
    }
}

impl Drop for Node {
    fn drop(&mut self) {
        // SAFETY: both pointers come from Box::into_raw in new, and nobody can use them after this. Wiping zeroed or
        // half initialised memory is fine too: the core only overwrites its btm_node_size() bytes.
        unsafe {
            btm_wipe(self.raw);
            drop(Box::from_raw(self.memory));
            drop(Box::from_raw(self.hooks));
        }
    }
}

fn check_layout() {
    let mut c = [0; 16];
    // SAFETY: layout.c writes exactly 16 numbers.
    unsafe { btm_rs_layout(c.as_mut_ptr()) };
    let rust = [
        size_of::<RawEvent>(),
        offset_of!(RawEvent, size),
        offset_of!(RawEvent, topic),
        offset_of!(RawEvent, channel_key),
        offset_of!(RawEvent, version),
        size_of::<RawConfig>(),
        offset_of!(RawConfig, seed),
        offset_of!(RawConfig, unix_time),
        size_of::<RawPeer>(),
        offset_of!(RawPeer, age_ms),
        size_of::<[u32; 9]>(),
        size_of::<RawPosition>(),
        offset_of!(RawPosition, rssi),
        MAX_LINKS,
        PEERS_MAX,
        ev::PASSED as usize, // the last event we know
    ];
    assert_eq!(rust, c, "btm.h has changed: update the structs in core.rs");
}

fn check(code: c_int) -> Result<(), Error> {
    match code {
        0 => Ok(()),
        -2 => Err(Error::Full),
        -3 => Err(Error::TooBig),
        -4 => Err(Error::NotFound),
        -5 => Err(Error::NoSession),
        _ => Err(Error::Invalid),
    }
}

fn c_string(s: &str) -> Result<CString, Error> {
    CString::new(s).map_err(|_| Error::Invalid) // it contains a zero byte
}

// SAFETY of the functions below: they work on their arguments only, with buffers of the sizes that btm.h states.

pub(crate) fn id_from_seed(seed: &[u8; 32]) -> PeerId {
    let mut id = [0; 16];
    unsafe { btm_id_from_seed(seed.as_ptr(), &mut id) };
    PeerId(id)
}

/// Whether a topic matches a pattern: `*` stands for one level, `**` for any number of levels.
pub fn topic_matches(pattern: &str, topic: &str) -> bool {
    match (c_string(pattern), c_string(topic)) {
        (Ok(p), Ok(t)) => unsafe { btm_topic_match(p.as_ptr(), t.as_ptr()) != 0 },
        _ => false,
    }
}

pub(crate) fn position_encode(p: &Position) -> [u8; 15] {
    let mut raw = RawPosition { stop: p.stopped.into(), ..RawPosition::default() };
    if let Some(f) = &p.fix {
        raw.has_position = 1;
        (raw.lat, raw.lon, raw.accuracy_m) = (f.latitude, f.longitude, f.accuracy as f32);
        raw.age_s = u16::try_from(f.age.as_secs()).unwrap_or(u16::MAX);
    }
    if let Some(s) = p.signal {
        (raw.has_signal, raw.rssi) = (1, s);
    }
    let mut out = [0; 15];
    unsafe { btm_position_encode(&raw, out.as_mut_ptr()) };
    out
}

pub(crate) fn position_decode(data: &[u8]) -> Option<Position> {
    let mut raw = RawPosition::default();
    if unsafe { btm_position_decode(data.as_ptr(), data.len(), &mut raw) } != 0 {
        return None;
    }
    let fix = (raw.has_position != 0).then(|| Fix {
        latitude: raw.lat,
        longitude: raw.lon,
        accuracy: raw.accuracy_m.into(),
        age: Duration::from_secs(raw.age_s.into()),
    });
    Some(Position { fix, signal: (raw.has_signal != 0).then_some(raw.rssi), stopped: raw.stop != 0 })
}

pub(crate) fn direction(from: &Fix, to: &Fix) -> (f64, f64) {
    let (mut distance, mut bearing) = (0.0, 0.0);
    unsafe { btm_direction(from.latitude, from.longitude, to.latitude, to.longitude, &mut distance, &mut bearing) };
    (distance, bearing)
}
