//! Links without Bluetooth: inside one process for tests and demos, or over any byte stream, such as a pipe to another
//! process or a socket.

use std::io;
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::mpsc;

use crate::messenger::{Link, Messenger};
use crate::types::Error;

/// How good the connection is that [`connect_with`] makes.
#[derive(Clone, Copy, Debug)]
pub struct Quality {
    /// The largest frame. 185 is usual between phones and computers.
    pub mtu: usize,
    /// The share of frames that vanish, from 0 to 1.
    pub loss: f64,
    /// How long each frame takes.
    pub delay: Duration,
}

impl Default for Quality {
    fn default() -> Self {
        Quality { mtu: 185, loss: 0.0, delay: Duration::ZERO }
    }
}

/// Join two messengers, as if their devices came into range.
pub fn connect(a: &Messenger, b: &Messenger) -> Result<(), Error> {
    connect_with(a, b, Quality::default())
}

pub fn connect_with(a: &Messenger, b: &Messenger, quality: Quality) -> Result<(), Error> {
    let (a, b) = (a.link_up(true, quality.mtu).ok_or(Error::Full)?, b.link_up(false, quality.mtu).ok_or(Error::Full)?);
    let ((to_b, from_a), (to_a, from_b)) = (mpsc::channel(8), mpsc::channel(8));
    tokio::spawn(run(a, to_b, from_b, quality));
    tokio::spawn(run(b, to_a, from_a, quality));
    Ok(())
}

/// Both ends stop as soon as one does, because each holds one half of both channels.
async fn run(link: Link, to: mpsc::Sender<Vec<u8>>, mut from: mpsc::Receiver<Vec<u8>>, quality: Quality) {
    let send = async {
        while let Some(frame) = link.next_frame().await {
            if !quality.delay.is_zero() {
                tokio::time::sleep(quality.delay).await;
            }
            if random() >= quality.loss && to.send(frame).await.is_err() {
                break;
            }
        }
    };
    let receive = async {
        while let Some(frame) = from.recv().await {
            link.receive(&frame);
        }
    };
    tokio::select! { () = send => {}, () = receive => {} }
}

/// From 0 up to 1, not including 1.
fn random() -> f64 {
    f64::from(getrandom::u32().unwrap_or(0)) / (f64::from(u32::MAX) + 1.0)
}

/// Talk over a byte stream until it ends: each frame follows its length, two bytes with the low one first. Exactly one
/// side is the `initiator`.
pub async fn over_stream(
    mesh: &Messenger,
    mut read: impl AsyncRead + Unpin,
    mut write: impl AsyncWrite + Unpin,
    initiator: bool,
) -> Result<(), Error> {
    let link = mesh.link_up(initiator, 512).ok_or(Error::Full)?;
    let send = async {
        while let Some(frame) = link.next_frame().await {
            let length = (frame.len() as u16).to_le_bytes(); // never more than 512
            write.write_all(&[&length[..], &frame].concat()).await?;
            write.flush().await?;
        }
        Ok(())
    };
    let receive = async {
        loop {
            let mut frame = vec![0; read.read_u16_le().await?.into()];
            read.read_exact(&mut frame).await?;
            link.receive(&frame);
        }
    };
    let result: io::Result<()> = tokio::select! { r = send => r, r = receive => r };
    let _ = write.shutdown().await; // tells the other side that we are gone
    match result {
        Err(e) if e.kind() != io::ErrorKind::UnexpectedEof => Err(e.into()),
        _ => Ok(()),
    }
}
