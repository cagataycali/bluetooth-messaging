//! What else there is, in small pieces, without Bluetooth:
//!
//!     cargo run --no-default-features --example tour
use std::time::Duration;

use bluetooth_messaging::local::{self, Quality};
use bluetooth_messaging::*;

#[tokio::main]
async fn main() -> Result<(), Error> {
    let ada = Messenger::new(
        Identity::new()?,
        "Ada",
        Options::default(),
    )?;
    let options = Options {
        auto_accept: 1_000_000, // bytes; larger ones are an Offer
        downloads: std::env::temp_dir().join("from-ada"),
        ..Options::default()
    };
    let ben = Messenger::new(Identity::new()?, "Ben", options)?;
    tokio::spawn(read(ben.clone(), ben.events()));
    local::connect_with(
        &ada,
        &ben,
        Quality {
            mtu: 185,
            loss: 0.01,
            delay: Duration::from_millis(1),
        },
    )?;

    let peer = ada.wait_for_peer("Ben").await?;
    println!("Found {:?} with the ID {}", peer.name, peer.id);
    send(&ada, &peer.id).await?;
    ask_twice(&ada, &peer.id).await?;
    publish(&ada, &ben).await?;
    position(&ada, &peer.id)?;
    // Let Ben print the rest.
    tokio::time::sleep(Duration::from_secs(1)).await;
    Ok(())
}

async fn send(
    mesh: &Messenger,
    to: &PeerId,
) -> Result<(), Error> {
    mesh.send(to, "A text")?.delivered().await?;

    let data =
        Content::data([1, 2, 3], "application/x-my-format");
    mesh.send(to, data)?.delivered().await?;

    // A file is read piece by piece, so it may be large.
    let mut file = Content::file("README.md")?;
    file.mime = "text/markdown".into();
    // Give up after ten minutes without progress.
    file.timeout = Some(Duration::from_secs(600));
    mesh.send(to, file)?.delivered().await?;

    let large = mesh.send(to, vec![0; 2_000_000])?;
    println!("Number {} is on its way", large.id);
    mesh.cancel(to, large.id, true)?;
    Ok(())
}

async fn ask_twice(
    mesh: &Messenger,
    to: &PeerId,
) -> Result<(), Error> {
    for _ in 0..2 {
        let question = mesh.send(to, "Are you there?")?;
        match question.delivered().await {
            Ok(()) => return Ok(()),
            Err(Error::NotDelivered(Reason::Timeout)) => {
                println!("Not in reach. Once more")
            }
            Err(Error::NotDelivered(why)) => {
                println!("Failed: {why}")
            }
            Err(other) => return Err(other),
        }
    }
    Err(Error::NotFound)
}

async fn publish(
    ada: &Messenger,
    ben: &Messenger,
) -> Result<(), Error> {
    ben.subscribe("workshop/**")?;
    let news = ada.publish("workshop/door", "open")?;
    println!("{} neighbour(s) pass it on", news.passed_to);

    ada.publish_urgent("workshop/help", "Ben is hurt", None)?;

    // For you: 32 random bytes that only your group knows.
    let key = [7; 32];
    ben.join_channel(&key)?;
    ada.publish_to_channel(&key, "workshop/plan", "At nine")?;
    Ok(())
}

fn position(
    mesh: &Messenger,
    to: &PeerId,
) -> Result<(), Error> {
    let fix = Fix {
        latitude: 52.5163,
        longitude: 13.3777,
        accuracy: 8.0,
        age: Duration::ZERO,
    };
    mesh.send_position(
        to,
        &Position { fix: Some(fix), ..Position::default() },
    )?;

    let place = Place {
        latitude: 52.5163,
        longitude: 13.3777,
        label: "Meeting point".into(),
        ..Place::default()
    };
    // It travels as a text, which the apps show as a map.
    mesh.send(to, place.uri()?)?;
    Ok(())
}

async fn read(
    mesh: Messenger,
    mut events: Events,
) -> Result<(), Error> {
    while let Some(event) = events.next().await {
        match event {
            Event::Message(m) => match (m.text(), &m.payload) {
                (Some(text), _) => println!("Text: {text:?}"),
                (_, Payload::Data(d)) => {
                    println!("{} bytes", d.len())
                }
                (_, Payload::File(path)) => {
                    println!("{path:?}")
                }
            },
            Event::Offer(offer) if !offer.accepted => {
                if offer.size < 100_000_000 {
                    mesh.accept(&offer)?
                } else {
                    mesh.reject(&offer)?
                }
            }
            Event::Published {
                topic,
                data,
                urgent,
                channel,
                ..
            } => {
                println!(
                    "{topic}: {} (urgent: {urgent}, secret: {})",
                    String::from_utf8_lossy(&data),
                    channel.is_some()
                );
            }
            _ => {}
        }
    }
    Ok(())
}
