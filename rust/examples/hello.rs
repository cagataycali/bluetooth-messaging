//! Three devices in one program, without Bluetooth:
//!
//!     cargo run --no-default-features --example hello
use bluetooth_messaging::{
    Error, Event, Identity, Messenger, Options, local,
};

#[tokio::main]
async fn main() -> Result<(), Error> {
    let ada = device("Ada")?;
    let cleo = device("Cleo")?;
    let ben = device("Ben")?;
    let mut events = ben.events();

    // Ada and Ben are far from each other, Cleo is near both.
    local::connect(&ada, &cleo)?;
    local::connect(&cleo, &ben)?;

    let text = "Hello Ben, this came through Cleo.";
    ada.send(&ben.id(), text)?.delivered().await?;
    println!("Ada knows that it arrived.");

    while let Some(event) = events.next().await {
        if let Event::Message(m) = event {
            println!(
                "Ben got: {}",
                m.text().unwrap_or_default()
            );
            break;
        }
    }
    let passed = cleo.stats().forwarded;
    println!("Cleo passed on {passed} packets, all encrypted.");
    Ok(())
}

fn device(name: &str) -> Result<Messenger, Error> {
    Messenger::new(Identity::new()?, name, Options::default())
}
