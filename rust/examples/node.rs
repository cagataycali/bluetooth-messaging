//! A small command-line peer.
//!
//!     cargo run --example node -- listen              show what happens, and relay for others
//!     cargo run --example node -- send Ada "Hello"    to a name, an ID or the beginning of an ID
//!     cargo run --example node -- file Ada photo.jpg
//!     cargo run --example node -- publish chat/public "Hello everybody"
use std::time::{Duration, Instant};

use bluetooth_messaging::{
    Content, Error, Event, Identity, Messenger, Options,
    Payload, bluetooth,
};
use tokio::time::{sleep, timeout};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> =
        args.iter().map(String::as_str).collect();

    let identity = Identity::load("identity")?; // keep this file: it is this peer's address
    let mesh = Messenger::new(
        identity,
        "Rust node",
        Options::default(),
    )?;
    println!("{}", mesh.id());
    tokio::spawn(show(mesh.clone()));
    bluetooth::start(&mesh).await?;

    match args[..] {
        ["send", to, text] => send(&mesh, to, text.into()).await?,
        ["file", to, path] => send(&mesh, to, Content::file(path)?).await?,
        ["publish", topic, text] => {
            let somebody = async {
                while mesh.peers().is_empty() {
                    sleep(Duration::from_millis(100)).await;
                }
            };
            timeout(Duration::from_secs(60), somebody).await.map_err(|_| Error::NotFound)?;
            let n = mesh.publish(topic, text)?.passed_to;
            println!("{n} device(s) next to us have it and pass it on");
        }
        ["listen"] => std::future::pending().await,
        _ => return Err("usage: node listen | send PEER TEXT | file PEER PATH | publish TOPIC TEXT".into()),
    }
    sleep(Duration::from_secs(3)).await; // for an answer
    mesh.stop().await;
    Ok(())
}

async fn send(
    mesh: &Messenger,
    to: &str,
    content: Content,
) -> Result<(), Error> {
    let found = timeout(
        Duration::from_secs(60),
        mesh.wait_for_peer(to),
    )
    .await;
    let peer = found.map_err(|_| Error::NotFound)??;
    println!("found {:?}, {} hop(s)", peer.name, peer.hops);
    let start = Instant::now();
    mesh.send(&peer.id, content)?.delivered().await?;
    println!(
        "delivered in {:.2} s",
        start.elapsed().as_secs_f32()
    );
    Ok(())
}

async fn show(mesh: Messenger) {
    mesh.subscribe("**").expect("a valid pattern");
    let mut events = mesh.events();
    while let Some(event) = events.next().await {
        // {:?} for everything that others chose, so that it cannot control the terminal.
        match event {
            Event::Bluetooth(state) => {
                println!("Bluetooth: {state:?}")
            }
            Event::PeerUp(p) => println!(
                "+ {} {:?}, {} hop(s)",
                p.id, p.name, p.hops
            ),
            Event::PeerDown(id) => println!("- {id}"),
            Event::Message(m) => match &m.payload {
                Payload::Data(d) => println!(
                    "{}: {:?}",
                    m.from.short(),
                    m.text().unwrap_or_else(|| format!(
                        "{} bytes",
                        d.len()
                    ))
                ),
                Payload::File(path) => println!(
                    "{}: {:?}, {} bytes, in {}",
                    m.from.short(),
                    m.name,
                    m.size,
                    path.display()
                ),
            },
            Event::Published {
                name,
                topic,
                data,
                urgent,
                ..
            } => {
                let mark = if urgent { "URGENT " } else { "" };
                println!(
                    "{mark}[{topic:?}] {name:?}: {:?}",
                    String::from_utf8_lossy(&data)
                );
            }
            Event::PassedOn { neighbors, .. } => println!(
                "now {neighbors} device(s) next to us have it"
            ),
            Event::OtherVersion { version } => {
                println!(
                    "A device near us uses version {version} of the messages, we use 2: update one of them"
                )
            }
            _ => {}
        }
    }
}
