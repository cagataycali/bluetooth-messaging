//! Messages, files and published data between nearby devices over a Bluetooth LE mesh, encrypted end to end, without
//! internet. Peers relay for each other.
//!
//! ```no_run
//! use bluetooth_messaging::{Event, Identity, Messenger, Options};
//!
//! # async fn example() -> Result<(), bluetooth_messaging::Error> {
//! let mesh = Messenger::new(Identity::load("identity")?, "Kitchen sensor", Options::default())?;
//! # #[cfg(feature = "bluetooth")]
//! bluetooth_messaging::bluetooth::start(&mesh).await?;
//! let mut events = mesh.events();
//! while let Some(event) = events.next().await {
//!     if let Event::Message(m) = event {
//!         mesh.send(&m.from, "got it")?.delivered().await?;
//!     }
//! }
//! # Ok(())
//! # }
//! ```
//!
//! Nobody outside the project has audited the encryption yet.
#![deny(unsafe_code)]

#[cfg(feature = "bluetooth")]
pub mod bluetooth;
mod core;
mod identity;
pub mod local;
mod messenger;
mod place;
mod store;
mod types;

pub use crate::core::topic_matches;
pub use identity::Identity;
pub use messenger::{Content, Events, Link, Messenger, Transfer};
pub use place::Place;
pub use types::*;
