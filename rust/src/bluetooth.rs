//! Bluetooth on macOS, Linux and Windows, through `btleplug`.
//!
//! This side only looks for others and connects to them ("central"). btleplug cannot advertise, so nobody can connect
//! to us, and two programs that both use this crate do not find each other directly. They need somebody in between who
//! does both, such as a phone with the app or the Python package on macOS or Linux, which then relays for them.

use std::collections::HashMap;
use std::pin::Pin;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::Relaxed};
use std::time::{Duration, Instant};

use btleplug::api::{
    Central as _, CentralEvent, CentralState, Characteristic, Manager as _, Peripheral as _, RetrievePeripheralsOptions, ScanFilter,
    ValueNotification, WriteType,
};
use btleplug::platform::{Adapter, Manager, Peripheral, PeripheralId};
use futures_util::{Stream, StreamExt};
use tokio::sync::Notify;
use tokio::task::JoinSet;
use tokio::time::{sleep, timeout};
use uuid::{Uuid, uuid};

use crate::messenger::{Host, Link, Messenger};
use crate::types::{Bluetooth, Error, Event, PeerId};

const SERVICE: Uuid = uuid!("DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B");
const RX: Uuid = uuid!("D69CB6C8-0F90-4021-8CCB-FFE38E88DB42"); // we write
const TX: Uuid = uuid!("7081A1BA-C1A4-4695-9877-924F7222F23B"); // the other side notifies
const MAX_CONNECTIONS: usize = 6;
const DEFAULT_MTU: u16 = 23;
/// A write that takes longer will never end: the system's message that there is room again can get lost.
const STUCK: Duration = Duration::from_secs(10);
/// BlueZ often fails when it has to scan and connect at once.
const SCAN_OR_CONNECT: bool = cfg!(target_os = "linux");

impl From<btleplug::Error> for Error {
    fn from(e: btleplug::Error) -> Self {
        Error::Bluetooth(e.to_string())
    }
}

/// Search for others and connect to them until the messenger stops. On macOS the terminal or app that runs the program
/// needs the Bluetooth permission.
pub async fn start(mesh: &Messenger) -> Result<(), Error> {
    let adapters = Manager::new().await?.adapters().await?;
    let adapter = adapters.into_iter().next().ok_or_else(|| Error::Bluetooth("no adapter found".into()))?;
    let events = adapter.events().await?;
    let central = Central {
        host: mesh.host().clone(),
        adapter,
        connections: HashMap::new(),
        tasks: JoinSet::new(),
        history: HashMap::new(),
        traffic: Arc::default(),
        phase: 0,
        scanning: false,
        on: false,
    };
    tokio::spawn(central.run(events));
    Ok(())
}

struct Central {
    host: Host,
    adapter: Adapter,
    connections: HashMap<PeripheralId, Arc<Connection>>,
    tasks: JoinSet<(PeripheralId, End)>,
    history: HashMap<PeripheralId, History>,
    /// Frames since the last look.
    traffic: Arc<AtomicU32>,
    phase: u32,
    scanning: bool,
    on: bool,
}

#[derive(Default)]
struct Connection {
    linked: AtomicBool,
    gone: Notify,
}

/// How a connection ended, and who it was with.
enum End {
    Failed,
    Lost(Option<PeerId>),
    /// Closed because the mesh has a better connection to the same peer.
    Redundant(PeerId),
}

struct History {
    retry_at: Instant,
    failures: u32,
    peer: Option<PeerId>,
}

impl Central {
    async fn run(mut self, mut events: Pin<Box<dyn Stream<Item = CentralEvent> + Send>>) {
        let host = self.host.clone();
        let mut clock = tokio::time::interval(Duration::from_secs(2));
        let state = self.adapter.adapter_state().await.unwrap_or(CentralState::Unknown);
        self.state_changed(state);
        loop {
            tokio::select! {
                () = host.stopped() => break,
                _ = clock.tick() => self.tidy().await,
                Some(Ok((id, end))) = self.tasks.join_next() => self.ended(id, end),
                event = events.next() => match event {
                    None => break,
                    Some(CentralEvent::StateUpdate(state)) => self.state_changed(state),
                    Some(CentralEvent::DeviceDisconnected(id)) => {
                        if let Some(c) = self.connections.get(&id) {
                            c.gone.notify_one();
                        }
                    }
                    Some(
                        CentralEvent::DeviceDiscovered(id)
                        | CentralEvent::DeviceUpdated(id)
                        | CentralEvent::ServicesAdvertisement { id, .. }
                        | CentralEvent::RssiUpdate { id, .. },
                    ) => self.consider(id).await,
                    Some(_) => {}
                },
            }
        }
        let _ = self.adapter.stop_scan().await;
        while self.tasks.join_next().await.is_some() {} // they disconnect when the messenger stops
    }

    fn state_changed(&mut self, state: CentralState) {
        self.on = state == CentralState::PoweredOn;
        if !self.on {
            self.scanning = false;
            self.connections.values().for_each(|c| c.gone.notify_one());
        }
        self.host.emit(Event::Bluetooth(match state {
            CentralState::PoweredOn => Bluetooth::On,
            CentralState::PoweredOff => Bluetooth::Off,
            CentralState::Unknown => Bluetooth::Unavailable,
        }));
    }

    /// Scanning shares the radio with our connections, so it stops during transfers and runs a quarter of the time
    /// once we are connected to someone.
    async fn tidy(&mut self) {
        let busy = self.traffic.swap(0, Relaxed) > 20;
        let linked = self.connections.values().any(|c| c.linked.load(Relaxed));
        self.phase = (self.phase + 1) % 8;
        if busy || (linked && self.phase >= 2) || (SCAN_OR_CONNECT && self.is_connecting()) {
            self.scan(false).await;
        } else if !self.scanning || self.phase.is_multiple_of(3) {
            self.scan(true).await;
            self.consider_connected().await;
        }
        let long_ago = Instant::now().checked_sub(Duration::from_secs(600));
        self.history.retain(|_, h| long_ago.is_none_or(|t| h.retry_at > t)); // addresses change all the time
    }

    async fn scan(&mut self, on: bool) {
        if self.scanning {
            let _ = self.adapter.stop_scan().await; // starting again makes the system report devices again
        }
        self.scanning = on && self.on && self.adapter.start_scan(ScanFilter { services: vec![SERVICE] }).await.is_ok();
    }

    /// A device that another program is connected to may not advertise. Not every system can tell.
    async fn consider_connected(&mut self) {
        let options = RetrievePeripheralsOptions { services: Some(vec![SERVICE]), ..Default::default() };
        for p in self.adapter.retrieve_peripherals(options).await.unwrap_or_default() {
            if p.is_connected().await.unwrap_or(false) {
                self.consider(p.id()).await;
            }
        }
    }

    fn is_connecting(&self) -> bool {
        self.connections.values().any(|c| !c.linked.load(Relaxed))
    }

    async fn consider(&mut self, id: PeripheralId) {
        if !self.on || self.connections.contains_key(&id) || self.connections.len() >= MAX_CONNECTIONS {
            return;
        }
        if SCAN_OR_CONNECT && self.is_connecting() {
            return;
        }
        if let Some(h) = self.history.get(&id)
            && (h.retry_at > Instant::now() || h.peer.is_some_and(|p| self.host.is_linked(&p.to_string())))
        {
            return;
        }
        let Ok(peripheral) = self.adapter.peripheral(&id).await else { return };
        let Ok(Some(about)) = peripheral.properties().await else { return };
        // macOS applies our filter itself. Elsewhere the scans of other programs bring in other devices.
        if !cfg!(target_vendor = "apple") && !about.services.contains(&SERVICE) {
            return;
        }
        // The advertised name is the beginning of the peer ID. Only a hint, to avoid double connections.
        let name = about.advertisement_name.or(about.local_name).unwrap_or_default();
        let is_hint = name.len() == 8 && name.bytes().all(|b| b.is_ascii_hexdigit());
        if is_hint && (self.host.id().short() == name || self.host.is_linked(&name)) {
            return;
        }
        if SCAN_OR_CONNECT {
            self.scan(false).await;
        }
        let connection = Arc::new(Connection::default());
        self.connections.insert(id.clone(), connection.clone());
        let (host, traffic) = (self.host.clone(), self.traffic.clone());
        self.tasks.spawn(async move { (id, connect(host, peripheral, connection, traffic).await) });
    }

    fn ended(&mut self, id: PeripheralId, end: End) {
        self.connections.remove(&id);
        let before = self.history.remove(&id);
        let (wait, failures, peer) = match end {
            End::Failed => {
                let failures = before.as_ref().map_or(0, |h| h.failures) + 1;
                (2u64.pow(failures.min(6)).min(60), failures, before.and_then(|h| h.peer))
            }
            End::Lost(peer) => (1, 0, peer),
            // Both connections may have shared one radio link: let the peer connect first.
            End::Redundant(peer) => (30, 0, Some(peer)),
        };
        self.history.insert(id, History { retry_at: Instant::now() + Duration::from_secs(wait), failures, peer });
    }
}

async fn connect(host: Host, peripheral: Peripheral, connection: Arc<Connection>, traffic: Arc<AtomicU32>) -> End {
    let opened = tokio::select! {
        r = timeout(Duration::from_secs(20), open(&host, &peripheral)) => r.ok().and_then(Result::ok),
        () = connection.gone.notified() => None,
        () = host.stopped() => None,
    };
    let mut link = None;
    if let Some((l, rx, notifications)) = opened {
        connection.linked.store(true, Relaxed);
        exchange(&l, &peripheral, &rx, notifications, &connection, &traffic).await;
        link = Some(l);
    }
    // The link lives until here, because Messenger::stop waits for the last one.
    let _ = timeout(Duration::from_secs(5), peripheral.disconnect()).await;
    let Some(link) = link else { return End::Failed };
    let (closed, peer) = (link.is_closed(), link.peer());
    drop(link);
    match peer {
        Some(p) if closed && host.is_linked(&p.to_string()) => End::Redundant(p),
        None if closed => End::Failed, // it never said who it is
        peer => End::Lost(peer),
    }
}

type Notifications = Pin<Box<dyn Stream<Item = ValueNotification> + Send>>;

async fn open(host: &Host, peripheral: &Peripheral) -> Result<(Link, Characteristic, Notifications), Error> {
    peripheral.connect().await?;
    peripheral.discover_services().await?;
    let characteristics = peripheral.characteristics();
    let find = |uuid| {
        let found = characteristics.iter().find(|c| c.service_uuid == SERVICE && c.uuid == uuid).cloned();
        found.ok_or_else(|| Error::Bluetooth("the device does not offer the messaging service".into()))
    };
    let (rx, tx) = (find(RX)?, find(TX)?);
    let notifications = peripheral.notifications().await?; // before subscribing, so that none is missed
    peripheral.subscribe(&tx).await?;
    let mtu = match peripheral.mtu() {
        0..=DEFAULT_MTU => 0, // also what systems say that do not know: let the core measure
        mtu => usize::from(mtu - 3),
    };
    let link = host.link_up(true, mtu).ok_or(Error::Full)?;
    Ok((link, rx, notifications))
}

/// Moves frames until the connection or the messenger ends.
async fn exchange(
    link: &Link,
    peripheral: &Peripheral,
    rx: &Characteristic,
    mut notifications: Notifications,
    connection: &Connection,
    traffic: &AtomicU32,
) {
    let send = async {
        while let Some(frame) = link.next_frame().await {
            traffic.fetch_add(1, Relaxed);
            let write = peripheral.write(rx, &frame, WriteType::WithoutResponse);
            if !matches!(timeout(STUCK, write).await, Ok(Ok(()))) {
                break; // we connect again, which starts Bluetooth's part afresh
            }
        }
    };
    let receive = async {
        while let Some(n) = notifications.next().await {
            if n.uuid == TX {
                traffic.fetch_add(1, Relaxed);
                link.receive(&n.value);
            }
        }
    };
    let watch = async {
        // Events about disconnecting can get lost when many arrive at once.
        while peripheral.is_connected().await.unwrap_or(false) {
            sleep(Duration::from_secs(5)).await;
        }
    };
    tokio::select! {
        () = send => {}
        () = receive => {}
        () = watch => {}
        () = connection.gone.notified() => {}
    }
}
