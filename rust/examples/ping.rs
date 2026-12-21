//! Answers "ping" over Bluetooth: cargo run --example ping
use bluetooth_messaging::{
    Error, Event, Identity, Messenger, Options, bluetooth,
};

#[tokio::main]
async fn main() -> Result<(), Error> {
    // A file in this folder, made at the first start.
    let identity = Identity::load("identity")?;
    let mesh = Messenger::new(
        identity,
        "Workshop",
        Options::default(),
    )?;
    let mut events = mesh.events();
    bluetooth::start(&mesh).await?;
    println!("My ID is {}", mesh.id());

    while let Some(event) = events.next().await {
        match event {
            Event::Bluetooth(state) => {
                println!("Bluetooth: {state:?}")
            }
            Event::PeerUp(peer) => {
                println!("{:?} is in reach", peer.name)
            }
            Event::Message(m) => {
                println!("{} wrote {:?}", m.from, m.text());
                // Two that answer everything would never stop.
                if m.text().as_deref() == Some("ping") {
                    mesh.send(&m.from, "pong")?;
                }
            }
            _ => {}
        }
    }
    Ok(())
}
