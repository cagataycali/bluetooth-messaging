use std::collections::HashMap;
use std::fmt;
use std::fs::{self, File};
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, UNIX_EPOCH};

use tokio::sync::{Notify, mpsc, oneshot, watch};

use crate::core::{self, CoreEvent, MAX_LINKS, Node, Source, ev};
use crate::identity::Identity;
use crate::types::*;

/// Sends messages, files and published data to nearby devices. Clones are handles to the same messenger, which stops
/// when the last one is dropped.
#[derive(Clone)]
pub struct Messenger {
    host: Host,
    _stop: Arc<StopOnDrop>,
}

struct StopOnDrop(Host);

impl Drop for StopOnDrop {
    fn drop(&mut self) {
        self.0.stop();
    }
}

/// What the tasks of a messenger and its transports hold. It does not keep the messenger running.
#[derive(Clone)]
pub(crate) struct Host(Arc<Shared>);

struct Shared {
    id: PeerId,
    state: Mutex<State>,
    /// Something happened that the core's timers, events or queues have to follow.
    changed: Notify,
    stopped: watch::Sender<bool>,
}

struct State {
    node: Node,
    links: [Option<Arc<LinkState>>; MAX_LINKS],
    waiting: HashMap<u32, oneshot::Sender<Result<(), Error>>>,
    listeners: Vec<mpsc::UnboundedSender<Event>>,
}

#[derive(Default)]
struct LinkState {
    ready: Notify,
    closed: AtomicBool,
}

/// What to send. A `&str` or `String` becomes a text message, bytes become data, and [`Content::file`] sends a file
/// without loading it into memory.
#[derive(Debug)]
pub struct Content {
    source: Source,
    size: u64,
    pub kind: Kind,
    pub mime: String,
    pub name: String,
    /// Fail after this long without progress. None uses [`Options::timeout`].
    pub timeout: Option<Duration>,
}

impl Content {
    fn new(source: Source, size: u64, kind: Kind, mime: &str) -> Content {
        Content { source, size, kind, mime: mime.into(), name: String::new(), timeout: None }
    }
    pub fn data(data: impl Into<Vec<u8>>, mime: &str) -> Content {
        let data = data.into();
        let size = data.len() as u64;
        Content::new(Source::Data(data), size, Kind::Data, mime)
    }
    /// Do not change the file before the transfer ends. Set `kind` and `mime` to have it shown as a photo, for example.
    pub fn file(path: impl AsRef<Path>) -> io::Result<Content> {
        let file = File::open(&path)?;
        let size = file.metadata()?.len();
        let mut content = Content::new(Source::File(file), size, Kind::File, "application/octet-stream");
        content.name = path.as_ref().file_name().unwrap_or_default().to_string_lossy().into_owned();
        Ok(content)
    }
}
impl From<String> for Content {
    fn from(text: String) -> Content {
        Content { kind: Kind::Text, ..Content::data(text, "text/plain") }
    }
}
impl From<&str> for Content {
    fn from(text: &str) -> Content {
        text.to_owned().into()
    }
}
impl From<Vec<u8>> for Content {
    fn from(data: Vec<u8>) -> Content {
        Content::data(data, "")
    }
}

/// An outgoing message on its way. Dropping this does not stop it, [`Messenger::cancel`] does.
#[derive(Debug)]
pub struct Transfer {
    /// The number in events about this transfer.
    pub id: u32,
    result: oneshot::Receiver<Result<(), Error>>,
}

impl Transfer {
    /// Waits until the recipient's device has confirmed the complete message.
    pub async fn delivered(self) -> Result<(), Error> {
        self.result.await.unwrap_or(Err(Error::Stopped))
    }
}

/// Everything that happens, see [`Messenger::events`].
pub struct Events(mpsc::UnboundedReceiver<Event>);

impl Events {
    /// None once the messenger has stopped.
    pub async fn next(&mut self) -> Option<Event> {
        self.0.recv().await
    }
}

impl Messenger {
    /// Needs a running tokio runtime. Nobody is reachable until a transport is started, for example with
    /// `bluetooth::start`.
    pub fn new(identity: Identity, name: &str, options: Options) -> Result<Messenger, Error> {
        fs::create_dir_all(&options.downloads)?;
        let state = State {
            node: Node::new(&identity.seed, name, &options)?,
            links: Default::default(),
            waiting: HashMap::new(),
            listeners: Vec::new(),
        };
        let (id, state) = (identity.id(), Mutex::new(state));
        let host = Host(Arc::new(Shared { id, state, changed: Notify::new(), stopped: watch::channel(false).0 }));
        tokio::spawn(drive(host.clone()));
        Ok(Messenger { _stop: Arc::new(StopOnDrop(host.clone())), host })
    }

    pub fn id(&self) -> PeerId {
        self.host.id()
    }

    /// Leave the mesh, and wait a moment for the connections to close. Transfers that are not finished fail.
    pub async fn stop(&self) {
        self.host.stop();
        let closed = async {
            while self.host.lock().links.iter().any(Option::is_some) {
                self.host.0.changed.notified().await; // every link that ends says so
            }
        };
        let _ = tokio::time::timeout(Duration::from_secs(3), closed).await;
    }

    /// Everything that happens from now on, starting with the peers already known. Keep reading: events wait in
    /// memory until you do.
    pub fn events(&self) -> Events {
        let (sender, receiver) = mpsc::unbounded_channel();
        let _ = self.host.act(|s| {
            s.node.peers().into_iter().for_each(|p| drop(sender.send(Event::PeerUp(p))));
            s.listeners.push(sender);
            Ok(())
        });
        Events(receiver)
    }

    // ---- Sending ----

    /// Send a message, encrypted end to end. A peer that is out of range is waited for until the timeout.
    pub fn send(&self, to: &PeerId, content: impl Into<Content>) -> Result<Transfer, Error> {
        let c = content.into();
        self.host.act(|s| {
            let id = s.node.send(to, c.kind, &c.mime, &c.name, c.source, c.size, c.timeout.unwrap_or_default())?;
            let (sender, result) = oneshot::channel();
            s.waiting.insert(id, sender);
            Ok(Transfer { id, result })
        })
    }
    /// Stop an outgoing or incoming transfer.
    pub fn cancel(&self, peer: &PeerId, transfer: u32, outgoing: bool) -> Result<(), Error> {
        self.host.act(|s| {
            s.node.cancel(peer, transfer, outgoing)?;
            if outgoing {
                s.sent(transfer, Err(Error::NotDelivered(Reason::Cancelled)));
            } else {
                s.node.store().forget(peer, transfer);
            }
            Ok(())
        })
    }
    pub fn accept(&self, offer: &Offer) -> Result<(), Error> {
        self.host.act(|s| s.node.accept(&offer.from, offer.transfer))
    }
    pub fn reject(&self, offer: &Offer) -> Result<(), Error> {
        self.host.act(|s| {
            s.node.store().forget(&offer.from, offer.transfer);
            s.node.reject(&offer.from, offer.transfer)
        })
    }
    /// One small encrypted packet, at most 440 bytes, that is not repeated when it gets lost. The first may only set up
    /// encryption and fail with [`Error::NoSession`]. With `bulk` it waits behind everything else.
    pub fn datagram(&self, to: &PeerId, data: &[u8], bulk: bool) -> Result<(), Error> {
        self.host.act(|s| s.node.datagram(to, data, bulk))
    }
    /// Share a position or signal reading with a peer, encrypted. Repeat it every few seconds: single updates can get
    /// lost. For a fixed [`Place`](crate::Place), send its URI as text with `mesh.send(&ada, place.uri()?)`.
    pub fn send_position(&self, to: &PeerId, position: &Position) -> Result<(), Error> {
        match self.datagram(to, &core::position_encode(position), false) {
            Err(Error::NoSession) => Ok(()), // the next one will arrive
            result => result,
        }
    }

    // ---- Publishing ----

    /// Publish up to 320 bytes to everybody in the mesh. It is signed, and everybody can read it. Nobody confirms it, but
    /// [`Publication::passed_to`] says how many devices next to us have it. [`Error::Full`]: try again shortly.
    pub fn publish(&self, topic: &str, data: impl AsRef<[u8]>) -> Result<Publication, Error> {
        self.host.act(|s| s.node.publish(topic, data.as_ref(), None, false))
    }
    /// Like `publish`, but only those who hold the key can read it, see [`Messenger::join_channel`].
    pub fn publish_to_channel(&self, key: &[u8; 32], topic: &str, data: impl AsRef<[u8]>) -> Result<Publication, Error> {
        self.host.act(|s| s.node.publish(topic, data.as_ref(), Some(key), false))
    }
    /// For calls for help: it overtakes everything else on its way. 240 bytes always fit. Three can go at once and then
    /// one every 20 seconds; more than that travel like any other. If all queues are full, it waits for room.
    pub fn publish_urgent(&self, topic: &str, data: impl AsRef<[u8]>, channel: Option<&[u8; 32]>) -> Result<Publication, Error> {
        self.host.act(|s| s.node.publish(topic, data.as_ref(), channel, true))
    }
    /// Receive [`Event::Published`] for matching topics: `*` stands for one level, `**` for any number of levels.
    pub fn subscribe(&self, pattern: &str) -> Result<(), Error> {
        self.host.act(|s| s.node.subscribe(pattern))
    }
    pub fn unsubscribe(&self, pattern: &str) -> Result<(), Error> {
        self.host.act(|s| s.node.unsubscribe(pattern))
    }
    /// Read what others publish with this key, on topics we subscribe to.
    pub fn join_channel(&self, key: &[u8; 32]) -> Result<(), Error> {
        self.host.act(|s| s.node.add_channel(key))
    }
    pub fn leave_channel(&self, key: &[u8; 32]) -> Result<(), Error> {
        self.host.act(|s| s.node.remove_channel(key))
    }

    // ---- The network ----

    pub fn rename(&self, name: &str) -> Result<(), Error> {
        self.host.act(|s| s.node.set_name(name))
    }
    pub fn peers(&self) -> Vec<Peer> {
        self.host.lock().node.peers()
    }
    /// Who a peer, or with None this device, is directly connected to. With `peers` it is the map of the network.
    pub fn neighbors(&self, of: Option<&PeerId>) -> Vec<PeerId> {
        self.host.lock().node.neighbors(of)
    }
    pub fn stats(&self) -> Stats {
        let s = self.host.lock();
        Stats { links: s.links.iter().flatten().count() as u32, ..s.node.stats() }
    }
    /// Waits until a peer with this exact name, or this ID or beginning of an ID (8 digits or more), is reachable.
    pub async fn wait_for_peer(&self, name_or_id: &str) -> Result<Peer, Error> {
        let digits = name_or_id.to_ascii_lowercase();
        let mut events = self.events();
        while let Some(e) = events.next().await {
            if let Event::PeerUp(p) | Event::PeerUpdated(p) = e
                && (p.name == name_or_id || digits.len() >= 8 && p.id.to_string().starts_with(&digits))
            {
                return Ok(p);
            }
        }
        Err(Error::Stopped)
    }

    /// For a transport of your own: a connection to another device came up. `initiator`: we opened it. `mtu`: the
    /// largest frame it can send, or 0 if unknown, then it is measured. None if there are too many connections.
    pub fn link_up(&self, initiator: bool, mtu: usize) -> Option<Link> {
        self.host.link_up(initiator, mtu)
    }
    #[cfg(feature = "bluetooth")]
    pub(crate) fn host(&self) -> &Host {
        &self.host
    }
}

impl fmt::Debug for Messenger {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Messenger({})", self.id())
    }
}

/// One connection to another device. The transport moves frames between it and the radio, and drops it when the
/// connection is gone.
pub struct Link {
    host: Host,
    index: usize,
    state: Arc<LinkState>,
}

impl Link {
    /// One frame arrived.
    pub fn receive(&self, frame: &[u8]) {
        let _ = self.host.act(|s| {
            s.node.link_received(self.index, frame);
            Ok(())
        });
    }
    /// Waits for the next frame to send. None: close the connection. If you cannot, because the other side opened it, drop
    /// this link, and call [`Messenger::link_up`] again when more frames arrive. Nothing is lost if the future is dropped
    /// while waiting.
    pub async fn next_frame(&self) -> Option<Vec<u8>> {
        let mut stopped = self.host.0.stopped.subscribe();
        loop {
            if *stopped.borrow() || self.is_closed() {
                return None;
            }
            if let Some(frame) = self.host.lock().node.link_next(self.index) {
                return Some(frame);
            }
            self.host.0.changed.notify_one(); // what we sent may have started timers
            tokio::select! {
                () = self.state.ready.notified() => {}
                _ = stopped.changed() => {}
            }
        }
    }
    /// The mesh does not want this connection any more: it has a better one to the same peer, or this one is dead.
    pub fn is_closed(&self) -> bool {
        self.state.closed.load(Relaxed)
    }
    /// Who is at the other end. None until it has announced itself.
    pub fn peer(&self) -> Option<PeerId> {
        self.host.lock().node.link_peer(self.index)
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        let mut s = self.host.lock();
        s.links[self.index] = None;
        s.node.link_down(self.index);
        drop(s);
        self.host.0.changed.notify_one();
    }
}

impl Host {
    pub fn id(&self) -> PeerId {
        self.0.id
    }
    /// Returns once the messenger has stopped.
    #[cfg(feature = "bluetooth")]
    pub async fn stopped(&self) {
        let _ = self.0.stopped.subscribe().wait_for(|s| *s).await;
    }
    pub fn link_up(&self, initiator: bool, mtu: usize) -> Option<Link> {
        self.act(|s| {
            let index = s.links.iter().position(Option::is_none).ok_or(Error::Full)?;
            s.node.link_up(index, initiator, mtu)?;
            let state = Arc::new(LinkState::default());
            s.links[index] = Some(state.clone());
            Ok(Link { host: self.clone(), index, state })
        })
        .ok()
    }
    /// Whether a link leads to a peer whose ID begins with these digits.
    #[cfg(feature = "bluetooth")]
    pub fn is_linked(&self, id: &str) -> bool {
        let s = self.lock();
        let up = (0..MAX_LINKS).filter(|i| s.links[*i].is_some());
        up.filter_map(|i| s.node.link_peer(i)).any(|p| p.to_string().starts_with(id))
    }
    #[cfg(feature = "bluetooth")]
    pub fn emit(&self, event: Event) {
        self.lock().emit(event);
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.0.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
    /// Do something with the core, and let `drive` follow it up.
    fn act<T>(&self, f: impl FnOnce(&mut State) -> Result<T, Error>) -> Result<T, Error> {
        let mut s = self.lock();
        if *self.0.stopped.borrow() {
            return Err(Error::Stopped);
        }
        let result = f(&mut s);
        self.0.changed.notify_one();
        result
    }
    fn stop(&self) {
        let mut s = self.lock();
        self.0.stopped.send_replace(true);
        s.waiting.clear();
        s.listeners.clear();
        s.node.store().clear();
    }
}

/// Runs timers, hands out events and wakes the links that have something to send.
async fn drive(host: Host) {
    let mut stopped = host.0.stopped.subscribe();
    while !*stopped.borrow() {
        let wait = host.lock().turn();
        tokio::select! {
            () = tokio::time::sleep(wait) => {}
            () = host.0.changed.notified() => {}
            _ = stopped.changed() => {}
        }
    }
}

impl State {
    fn turn(&mut self) -> Duration {
        let wait = self.node.tick();
        loop {
            let events = self.node.take_events();
            if events.is_empty() {
                break;
            }
            events.into_iter().for_each(|e| self.handle(e));
        }
        for (i, link) in self.links.iter().enumerate() {
            if let Some(link) = link.as_ref().filter(|_| self.node.link_pending(i)) {
                link.ready.notify_one();
            }
        }
        wait
    }

    fn emit(&mut self, event: Event) {
        self.listeners.retain(|l| l.send(event.clone()).is_ok());
    }
    /// An outgoing transfer ended.
    fn sent(&mut self, transfer: u32, result: Result<(), Error>) {
        self.node.release(transfer);
        if let Some(w) = self.waiting.remove(&transfer) {
            let _ = w.send(result); // nobody has to wait
        }
    }

    fn handle(&mut self, e: CoreEvent) {
        let (peer, transfer) = (e.peer, e.transfer);
        let event = match e.what {
            _ if e.refused => Event::Failed { peer, transfer, outgoing: false, reason: Reason::Unreadable },
            ev::PEER_UP => Event::PeerUp(Peer::new(peer, e.name, e.hops, e.caps)),
            ev::PEER_UPDATE => Event::PeerUpdated(Peer::new(peer, e.name, e.hops, e.caps)),
            ev::PEER_DOWN => Event::PeerDown(peer),
            ev::SESSION => Event::Secured(peer),
            // What arrives is in the store already, see Store::take.
            ev::OFFER => {
                let (kind, mime, name, size, accepted) = (e.kind, e.mime, e.name, e.size, e.accepted);
                Event::Offer(Offer { from: peer, transfer, kind, mime, name, size, accepted })
            }
            ev::CHUNK => Event::Receiving { from: peer, transfer, bytes: e.offset, size: e.size },
            ev::MESSAGE | ev::RECEIVED => {
                let payload = e.file.map_or(Payload::Data(e.data), Payload::File);
                Event::Message(Message { from: peer, transfer, kind: e.kind, mime: e.mime, name: e.name, size: e.size, payload })
            }
            ev::PROGRESS => Event::Sending { to: peer, transfer, bytes: e.offset, size: e.size },
            ev::DELIVERED => {
                self.sent(transfer, Ok(()));
                Event::Delivered { to: peer, transfer }
            }
            ev::FAILED => {
                let reason = Reason::from_raw(e.reason);
                if e.outgoing {
                    self.sent(transfer, Err(Error::NotDelivered(reason)));
                } else {
                    self.node.store().forget(&peer, transfer);
                }
                Event::Failed { peer, transfer, outgoing: e.outgoing, reason }
            }
            ev::PUBLISH => {
                let sent = (e.time != 0).then(|| UNIX_EPOCH + Duration::from_secs(e.time.into()));
                Event::Published { from: peer, name: e.name, topic: e.topic, data: e.data, channel: e.channel, urgent: e.urgent, sent }
            }
            ev::PASSED => Event::PassedOn { publication: transfer, neighbors: e.offset as usize, to: peer },
            ev::DATAGRAM => match core::position_decode(&e.data) {
                Some(position) => Event::Position { from: peer, position },
                None => Event::Datagram { from: peer, data: e.data },
            },
            ev::LINK_CLOSE => {
                if let Some(Some(link)) = self.links.get(e.link) {
                    link.closed.store(true, Relaxed);
                    link.ready.notify_one();
                }
                return;
            }
            ev::LINK_VERSION => Event::OtherVersion { version: e.version },
            _ => return,
        };
        self.emit(event);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A device whose disk is full must not confirm what it could not keep.
    #[tokio::test]
    async fn what_cannot_be_written_is_not_delivered() {
        let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("no such folder");
        let mesh = |name, downloads| {
            let options = Options { auto_accept: 0, downloads, ..Options::default() };
            Messenger::new(Identity::new().unwrap(), name, options).unwrap()
        };
        let (a, b) = (mesh("Ada", std::env::temp_dir()), mesh("Ben", std::env::temp_dir()));
        crate::local::connect(&a, &b).unwrap();
        let mut events = b.events();
        let mut next = async |wanted: fn(&Event) -> bool| loop {
            let e = tokio::time::timeout(Duration::from_secs(20), events.next()).await.expect("took too long").unwrap();
            if wanted(&e) {
                return e;
            }
        };
        let file = || Content { kind: Kind::File, ..Content::data(vec![1; 600], "") };

        // The disk is full when the first of two parts arrives.
        let sending = a.send(&b.id(), file()).unwrap();
        let Event::Offer(offer) = next(|e| matches!(e, Event::Offer(_))).await else { unreachable!() };
        b.host.lock().node.store().break_files();
        b.accept(&offer).unwrap();
        assert!(matches!(sending.delivered().await, Err(Error::NotDelivered(Reason::Cancelled))));
        let end = next(|e| matches!(e, Event::Failed { .. } | Event::Message(_))).await;
        assert!(matches!(end, Event::Failed { outgoing: false, reason: Reason::Unreadable, .. }), "{end:?}");

        // There is not even room for a new file.
        *b.host.lock().node.store() = crate::store::Store::new(folder);
        let sending = a.send(&b.id(), file()).unwrap();
        assert!(matches!(sending.delivered().await, Err(Error::NotDelivered(Reason::Rejected))));
        let end = next(|e| matches!(e, Event::Failed { .. } | Event::Offer(_))).await;
        assert!(matches!(end, Event::Failed { outgoing: false, reason: Reason::Unreadable, .. }), "{end:?}");
    }
}
