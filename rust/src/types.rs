use std::fmt;
use std::io;
use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::time::{Duration, SystemTime};

use crate::core;

/// A peer's address: a 128-bit hash of its public keys. Only the holder of the matching private keys can use it, so
/// comparing IDs verifies a person or a device. Written as 32 hex digits.
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct PeerId(pub(crate) [u8; 16]);

impl PeerId {
    /// The first eight digits: enough to tell peers apart on screen, not enough to verify one.
    pub fn short(&self) -> String {
        self.to_string()[..8].into()
    }
}
impl fmt::Display for PeerId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.iter().try_for_each(|b| write!(f, "{b:02x}"))
    }
}
impl fmt::Debug for PeerId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PeerId({self})")
    }
}
impl FromStr for PeerId {
    type Err = Error;
    fn from_str(s: &str) -> Result<Self, Error> {
        if s.len() != 32 || !s.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(Error::Invalid);
        }
        u128::from_str_radix(s, 16).map(|n| PeerId(n.to_be_bytes())).map_err(|_| Error::Invalid)
    }
}

/// What a message holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Text = 1,
    Image = 2,
    Video = 3,
    Audio = 4,
    File = 5,
    Data = 6,
}

impl Kind {
    pub(crate) fn from_raw(k: u8) -> Kind {
        match k {
            1 => Kind::Text,
            2 => Kind::Image,
            3 => Kind::Video,
            4 => Kind::Audio,
            5 => Kind::File,
            _ => Kind::Data,
        }
    }
}

/// How a [`Messenger`](crate::Messenger) behaves. The defaults suit a computer.
#[derive(Clone, Debug)]
pub struct Options {
    /// Forward packets for other peers.
    pub relay: bool,
    /// Accept large transfers.
    pub media: bool,
    /// An embedded device that mostly publishes.
    pub sensor: bool,
    /// We accept few incoming connections: of two links to us, keep the one we opened ourselves.
    pub dials: bool,
    /// What happens to a private message that gets no answer. False: it is repeated on the usual way and over one other
    /// neighbour, the next one each time. True: over all neighbours at once, which finds a way around broken or hostile
    /// devices more often and sooner, but shows all of them who writes to whom (not what).
    pub wide: bool,
    /// Accept incoming transfers up to this many bytes without asking. Larger ones are an [`Event::Offer`] that waits
    /// for `accept` or `reject`.
    pub auto_accept: u32,
    /// A transfer fails after this long without progress.
    pub timeout: Duration,
    pub announce_every: Duration,
    /// Where received files are written.
    pub downloads: PathBuf,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            relay: true,
            media: true,
            sensor: false,
            dials: false,
            wide: false,
            auto_accept: 64 << 20,
            timeout: Duration::from_secs(120),
            announce_every: Duration::from_secs(30),
            downloads: std::env::temp_dir().join("bluetooth-messaging"),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Peer {
    pub id: PeerId,
    /// Chosen freely by its owner: it proves nothing.
    pub name: String,
    /// Devices between us and the peer. 0 means that it is in direct Bluetooth range.
    pub hops: u8,
    pub relay: bool,
    pub media: bool,
    pub sensor: bool,
}

impl Peer {
    pub(crate) fn new(id: PeerId, name: String, hops: u8, caps: u16) -> Peer {
        Peer { id, name, hops, relay: caps & 1 != 0, media: caps & 2 != 0, sensor: caps & 4 != 0 }
    }
}

/// What arrived.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Payload {
    Data(Vec<u8>),
    /// A received file. It is yours to move or delete.
    File(PathBuf),
}

#[derive(Clone, Debug)]
pub struct Message {
    pub from: PeerId,
    pub transfer: u32,
    pub kind: Kind,
    pub mime: String,
    /// Chosen by the sender: never use it as a path.
    pub name: String,
    pub size: u64,
    pub payload: Payload,
}

impl Message {
    /// The text of a text message.
    pub fn text(&self) -> Option<String> {
        match &self.payload {
            Payload::Data(d) if self.kind == Kind::Text => Some(String::from_utf8_lossy(d).into_owned()),
            _ => None,
        }
    }
    /// The bytes, unless they were stored as a file.
    pub fn data(&self) -> Option<&[u8]> {
        match &self.payload {
            Payload::Data(d) => Some(d),
            Payload::File(_) => None,
        }
    }
    pub fn path(&self) -> Option<&Path> {
        match &self.payload {
            Payload::Data(_) => None,
            Payload::File(p) => Some(p),
        }
    }
}

/// Somebody wants to send us something large.
#[derive(Clone, Debug)]
pub struct Offer {
    pub from: PeerId,
    pub transfer: u32,
    pub kind: Kind,
    pub mime: String,
    pub name: String,
    pub size: u64,
    /// False: nothing arrives until `accept`.
    pub accepted: bool,
}

/// What [`Messenger::events`](crate::Messenger::events) delivers. Handle the ones you need and leave the rest to `_ => {}`.
#[derive(Clone, Debug)]
#[non_exhaustive]
pub enum Event {
    Bluetooth(Bluetooth),
    PeerUp(Peer),
    /// Its name, distance or neighbours changed.
    PeerUpdated(Peer),
    PeerDown(PeerId),
    /// End-to-end encryption with this peer is established.
    Secured(PeerId),
    Message(Message),
    Offer(Offer),
    Receiving {
        from: PeerId,
        transfer: u32,
        bytes: u64,
        size: u64,
    },
    Sending {
        to: PeerId,
        transfer: u32,
        bytes: u64,
        size: u64,
    },
    /// The recipient's device confirmed the complete message.
    Delivered {
        to: PeerId,
        transfer: u32,
    },
    Failed {
        peer: PeerId,
        transfer: u32,
        outgoing: bool,
        reason: Reason,
    },
    Published {
        from: PeerId,
        /// Empty if we have not met the sender.
        name: String,
        topic: String,
        data: Vec<u8>,
        /// Which of our channel keys opened it: whoever sent it holds that key. None: everybody can read it.
        channel: Option<[u8; 32]>,
        /// A call for help.
        urgent: bool,
        /// When it was sent, by the clock of the sender. None if it has no clock.
        sent: Option<SystemTime>,
    },
    /// One more device next to us has a publication of ours that had to wait for it, see [`Publication`].
    PassedOn {
        /// Its [`Publication::number`].
        publication: u32,
        /// How many have it by now.
        neighbors: usize,
        to: PeerId,
    },
    /// Where a peer is, and how well it hears us.
    Position {
        from: PeerId,
        position: Position,
    },
    Datagram {
        from: PeerId,
        data: Vec<u8>,
    },
    /// A device is near that we cannot talk to until one of the two is updated. `version` is that of its messages: 1 is
    /// release 0.1 of this library, 2 is release 0.2.
    OtherVersion {
        version: u8,
    },
}

/// What became of something that we published. Nobody confirms that it was read.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Publication {
    /// Comes back in [`Event::PassedOn`].
    pub number: u32,
    /// How many devices next to us have it, and pass it on. A connection that has only just come up gets it as soon as
    /// the other side has shown who it is, within the next minute; then [`Event::PassedOn`] brings the new number.
    /// Nothing is kept for devices that come near later: for them, publish it again at their [`Event::PeerUp`].
    pub passed_to: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Bluetooth {
    On,
    Off,
    /// Still starting, missing, or this program has no permission: the system does not say which.
    Unavailable,
}

/// Why a transfer ended early.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    Unknown,
    Rejected,
    Cancelled,
    Timeout,
    PeerRestarted,
    Busy,
    /// The file could not be read or written.
    Unreadable,
}

impl Reason {
    pub(crate) fn from_raw(r: u8) -> Reason {
        match r {
            1 => Reason::Rejected,
            2 => Reason::Cancelled,
            3 => Reason::Timeout,
            4 => Reason::PeerRestarted,
            5 => Reason::Busy,
            6 => Reason::Unreadable,
            _ => Reason::Unknown,
        }
    }
}
impl fmt::Display for Reason {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Reason::Unknown => "unknown reason",
            Reason::Rejected => "rejected",
            Reason::Cancelled => "cancelled",
            Reason::Timeout => "timeout",
            Reason::PeerRestarted => "peer restarted",
            Reason::Busy => "busy",
            Reason::Unreadable => "unreadable",
        })
    }
}

#[derive(Debug)]
#[non_exhaustive]
pub enum Error {
    /// An argument is out of range, or a text contains a zero byte.
    Invalid,
    /// No room right now: try again later, or send less.
    Full,
    TooBig,
    NotFound,
    /// Encryption is being set up: try again shortly.
    NoSession,
    /// The message was not delivered.
    NotDelivered(Reason),
    /// The messenger has stopped.
    Stopped,
    Io(io::Error),
    Bluetooth(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Invalid => f.write_str("invalid argument"),
            Error::Full => f.write_str("too much is waiting already, try again shortly"),
            Error::TooBig => f.write_str("too big"),
            Error::NotFound => f.write_str("not found"),
            Error::NoSession => f.write_str("encryption is being set up, try again shortly"),
            Error::NotDelivered(r) => write!(f, "not delivered: {r}"),
            Error::Stopped => f.write_str("stopped"),
            Error::Io(e) => e.fmt(f),
            Error::Bluetooth(e) => write!(f, "Bluetooth: {e}"),
        }
    }
}
impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Error::Io(e) => Some(e),
            _ => None,
        }
    }
}
impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        Error::Io(e)
    }
}

/// Counters since the start.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Stats {
    pub received: u32,
    pub sent: u32,
    pub forwarded: u32,
    pub duplicates: u32,
    pub dropped: u32,
    pub invalid: u32,
    pub frames_lost: u32,
    pub retransmits: u32,
    pub handshakes: u32,
    /// Connections right now.
    pub links: u32,
}

/// What peers tell each other so that they can be found. Bluetooth alone gives a rough distance but no direction, so
/// the direction comes from each device's own position.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Position {
    pub fix: Option<Fix>,
    /// How strongly the sender hears the receiver of this message, in dBm.
    pub signal: Option<i8>,
    /// The sender no longer shares its position.
    pub stopped: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Fix {
    pub latitude: f64,
    pub longitude: f64,
    /// 68% of the time the true position is within this many metres.
    pub accuracy: f64,
    pub age: Duration,
}

impl Fix {
    /// Metres to another position, and the direction in degrees clockwise from true north.
    pub fn direction(&self, to: &Fix) -> (f64, f64) {
        core::direction(self, to)
    }
}
