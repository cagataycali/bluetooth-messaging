//! Against the Python package in another process: `BTM_PYTHON=/path/to/python cargo test --test python`, where that
//! Python has `bluetooth_messaging` installed. Without the variable the test does nothing.
use std::fs;
use std::path::PathBuf;
use std::process::Stdio;
use std::time::Duration;

use bluetooth_messaging::*;
use tokio::process::Command;
use tokio::time::timeout;

#[tokio::test]
async fn python_behind_a_rust_relay() {
    let Ok(python) = std::env::var("BTM_PYTHON") else {
        eprintln!("skipped: BTM_PYTHON is not set");
        return;
    };
    let folder = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(Identity::new().unwrap().id().to_string());
    let mesh = |name| Messenger::new(Identity::new().unwrap(), name, Options { downloads: folder.clone(), ..Options::default() }).unwrap();
    let (ada, relay) = (mesh("Ada"), mesh("Relay"));
    local::connect(&ada, &relay).unwrap();
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/python_peer.py");
    let mut child = Command::new(python).arg(script).stdin(Stdio::piped()).stdout(Stdio::piped()).kill_on_drop(true).spawn().unwrap();
    let (from, to) = (child.stdout.take().unwrap(), child.stdin.take().unwrap());
    let pipe = {
        let relay = relay.clone();
        tokio::spawn(async move { local::over_stream(&relay, from, to, true).await })
    };

    let test = async {
        let python = ada.wait_for_peer("Python").await.unwrap();
        assert_eq!(python.hops, 1);
        let mut events = ada.events();
        let mut answer = async || loop {
            if let Event::Message(m) = events.next().await.unwrap() {
                return m;
            }
        };
        ada.send(&python.id, "merhaba 👋").unwrap().delivered().await.unwrap();
        assert_eq!(answer().await.text().unwrap(), "merhaba 👋");

        let data: Vec<u8> = (0..200_003u32).map(|i| (i.wrapping_mul(i) >> 7) as u8).collect();
        ada.send(&python.id, Content::data(data.clone(), "application/x-test")).unwrap().delivered().await.unwrap();
        let m = answer().await;
        assert_eq!((m.mime.as_str(), m.data()), ("application/x-test", Some(&data[..])));

        let path = folder.join("photo.png");
        fs::write(&path, &data).unwrap();
        ada.send(&python.id, Content::file(&path).unwrap()).unwrap().delivered().await.unwrap();
        let m = answer().await;
        assert_eq!((m.name.as_str(), fs::read(m.path().unwrap()).unwrap()), ("photo.png", data));

        ada.subscribe("echo/**").unwrap();
        ada.publish("say/hello", "hello").unwrap();
        loop {
            if let Event::Published { from, topic, data, .. } = events.next().await.unwrap() {
                assert_eq!((from, topic.as_str(), &data[..]), (python.id, "echo/say/hello", &b"HELLO"[..]));
                break;
            }
        }
    };
    timeout(Duration::from_secs(60), test).await.expect("took too long");
    assert!(relay.stats().forwarded > 0);
    relay.stop().await;
    pipe.await.unwrap().unwrap();
    assert!(timeout(Duration::from_secs(10), child.wait()).await.unwrap().unwrap().success());
}
