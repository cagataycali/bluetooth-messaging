//! Messengers that talk to each other without Bluetooth.
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::time::{Duration, Instant, SystemTime};

use bluetooth_messaging::local::{self, Quality};
use bluetooth_messaging::*;
use tokio::time::{sleep, timeout};

/// A new folder among cargo's own temporary files.
struct Folder(PathBuf);

impl Folder {
    fn new() -> Folder {
        let path = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(Identity::new().unwrap().id().to_string());
        fs::create_dir_all(&path).unwrap();
        Folder(path)
    }
    fn options(&self) -> Options {
        Options { downloads: self.0.join("downloads"), ..Options::default() }
    }
    fn mesh(&self, name: &str) -> Messenger {
        Messenger::new(Identity::new().unwrap(), name, self.options()).unwrap()
    }
}

async fn soon<T>(f: impl Future<Output = T>) -> T {
    timeout(Duration::from_secs(60), f).await.expect("took too long")
}

async fn find<T>(events: &mut Events, pick: impl Fn(Event) -> Option<T>) -> T {
    soon(async {
        loop {
            if let Some(found) = pick(events.next().await.expect("stopped")) {
                return found;
            }
        }
    })
    .await
}

async fn message(events: &mut Events) -> Message {
    find(events, |e| if let Event::Message(m) = e { Some(m) } else { None }).await
}

/// Bytes that do not repeat, without a dependency.
fn noise(n: usize) -> Vec<u8> {
    let mut x = 1u32;
    let step = |_| {
        x = x.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (x >> 24) as u8
    };
    (0..n).map(step).collect()
}

#[tokio::test]
async fn text_data_and_files_through_a_relay() {
    let folder = Folder::new();
    let (a, r, b) = (folder.mesh("Ada"), folder.mesh("Relay"), folder.mesh("Ben"));
    local::connect(&a, &r).unwrap();
    local::connect(&r, &b).unwrap();
    let mut at_b = b.events();

    soon(a.send(&b.id(), "héllo 👋").unwrap().delivered()).await.unwrap();
    let m = message(&mut at_b).await;
    assert_eq!((m.text().unwrap().as_str(), m.from, m.kind), ("héllo 👋", a.id(), Kind::Text));

    let ben = soon(a.wait_for_peer("Ben")).await.unwrap();
    assert_eq!((ben.id, ben.hops), (b.id(), 1));
    assert_eq!(a.neighbors(None), [r.id()]);
    assert!(r.stats().forwarded > 0 && r.stats().links == 2);

    let data = noise(300_001);
    soon(a.send(&b.id(), Content::data(data.clone(), "application/x-test")).unwrap().delivered()).await.unwrap();
    let m = message(&mut at_b).await;
    assert_eq!((m.mime.as_str(), m.data()), ("application/x-test", Some(&data[..])));

    let path = folder.0.join("photo.jpg");
    fs::write(&path, &data).unwrap();
    let mut photo = Content::file(&path).unwrap();
    (photo.kind, photo.mime) = (Kind::Image, "image/jpeg".into());
    soon(a.send(&b.id(), photo).unwrap().delivered()).await.unwrap();
    let m = message(&mut at_b).await;
    assert_eq!((m.name.as_str(), m.kind, m.size), ("photo.jpg", Kind::Image, 300_001));
    let stored = m.path().unwrap();
    assert!(stored.extension().unwrap() == "jpg" && stored.file_name().unwrap() != "photo.jpg");
    assert_eq!(fs::read(stored).unwrap(), data);
}

#[tokio::test]
async fn a_bad_connection_loses_nothing() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    local::connect_with(&a, &b, Quality { loss: 0.05, ..Quality::default() }).unwrap();
    let mut at_b = b.events();
    let data = noise(100_000);
    soon(a.send(&b.id(), data.clone()).unwrap().delivered()).await.unwrap();
    assert_eq!(message(&mut at_b).await.data(), Some(&data[..]));
    assert!(a.stats().retransmits > 0);
}

#[tokio::test]
async fn rejected_cancelled_and_out_of_reach() {
    let folder = Folder::new();
    let a = folder.mesh("Ada");
    let b = Messenger::new(Identity::new().unwrap(), "Ben", Options { auto_accept: 10, ..folder.options() }).unwrap();
    local::connect(&a, &b).unwrap();
    let mut at_b = b.events();
    let offer = async |events: &mut Events| find(events, |e| if let Event::Offer(o) = e { Some(o) } else { None }).await;

    let sending = a.send(&b.id(), vec![0; 5000]).unwrap();
    let o = offer(&mut at_b).await;
    assert_eq!((o.accepted, o.size), (false, 5000));
    b.reject(&o).unwrap();
    assert!(matches!(soon(sending.delivered()).await, Err(Error::NotDelivered(Reason::Rejected))));

    let sending = a.send(&b.id(), vec![7; 5000]).unwrap();
    b.accept(&offer(&mut at_b).await).unwrap();
    soon(sending.delivered()).await.unwrap();
    assert_eq!(message(&mut at_b).await.data(), Some(&[7; 5000][..]));

    let nobody = Identity::new().unwrap().id();
    let patient = a.send(&nobody, "are you there?").unwrap();
    a.cancel(&nobody, patient.id, true).unwrap();
    assert!(matches!(soon(patient.delivered()).await, Err(Error::NotDelivered(Reason::Cancelled))));
    let mut short = Content::from("hello?");
    short.timeout = Some(Duration::from_millis(200));
    assert!(matches!(soon(a.send(&nobody, short).unwrap().delivered()).await, Err(Error::NotDelivered(Reason::Timeout))));
}

#[tokio::test]
async fn publishing_and_channels() {
    let folder = Folder::new();
    let (a, b, c) = (folder.mesh("Ada"), folder.mesh("Ben"), folder.mesh("Cleo"));
    local::connect(&a, &b).unwrap();
    local::connect(&a, &c).unwrap();
    let key = [9; 32];
    b.join_channel(&key).unwrap();
    b.subscribe("lab/**").unwrap();
    c.subscribe("lab/**").unwrap();
    let (mut at_b, mut at_c) = (b.events(), c.events());
    soon(b.wait_for_peer("Ada")).await.unwrap();
    soon(c.wait_for_peer(&a.id().short())).await.unwrap();

    let published = |e| if let Event::Published { name, topic, data, channel, .. } = e { Some((name, topic, data, channel)) } else { None };
    assert_eq!(a.publish_to_channel(&key, "lab/secret", "x").unwrap().passed_to, 2);
    a.publish("other/topic", "nobody asked").unwrap();
    a.publish("lab/open", "y").unwrap();
    assert_eq!(find(&mut at_b, published).await, ("Ada".into(), "lab/secret".into(), b"x".to_vec(), Some(key)));
    // Cleo does not hold the key, so the first she gets is the open one.
    assert_eq!(find(&mut at_c, published).await, ("Ada".into(), "lab/open".into(), b"y".to_vec(), None));
    assert!(matches!(a.publish("lab/open", [0; 321]), Err(Error::TooBig)));

    assert_eq!(c.publish_urgent("lab/help", [1; 240], None).unwrap().passed_to, 1);
    let urgent = |e| if let Event::Published { topic, urgent: true, sent, .. } = e { Some((topic, sent)) } else { None };
    let (topic, sent) = find(&mut at_b, urgent).await;
    let age = SystemTime::now().duration_since(sent.unwrap()).unwrap();
    assert!(topic == "lab/help" && age < Duration::from_secs(10), "{age:?}");
    assert_eq!(folder.mesh("Alone").publish("lab/open", "z").unwrap().passed_to, 0);
    assert!(topic_matches("a/*/c", "a/b/c") && !topic_matches("a/*", "a/b/c"));
}

/// A connection alone may lead to something that does not answer, so it counts only once the other side has shown itself.
#[tokio::test]
async fn a_publication_waits_for_neighbours_that_are_just_coming() {
    let folder = Folder::new();
    let (a, b, c) = (folder.mesh("Ada"), folder.mesh("Ben"), folder.mesh("Cleo"));
    let (mut at_a, mut at_b) = (a.events(), b.events());
    b.subscribe("chat/**").unwrap();
    let passed = |e| if let Event::PassedOn { publication, neighbors, to } = e { Some((publication, neighbors, to)) } else { None };
    local::connect(&a, &b).unwrap();
    let hello = a.publish("chat/public", "hello").unwrap();
    assert_eq!(hello.passed_to, 0);
    assert_eq!(find(&mut at_a, passed).await, (hello.number, 1, b.id()));
    find(&mut at_b, |e| matches!(e, Event::Published { data, .. } if data == b"hello").then_some(())).await;

    local::connect(&a, &c).unwrap();
    let again = a.publish("chat/public", "hello again").unwrap();
    assert_eq!((again.passed_to, again.number != hello.number), (1, true));
    assert_eq!(find(&mut at_a, passed).await, (again.number, 2, c.id()));
}

#[tokio::test]
async fn publishing_more_than_the_connection_can_carry() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    local::connect_with(&a, &b, Quality { delay: Duration::from_millis(20), ..Quality::default() }).unwrap();
    let mut at_b = b.events();
    b.subscribe("help").unwrap();
    soon(a.wait_for_peer("Ben")).await.unwrap();
    let full = (0..1000).find_map(|_| a.publish("sensor/noise", [0; 300]).err());
    assert!(matches!(full, Some(Error::Full)), "{full:?}");
    a.publish_urgent("help", "I need help", None).unwrap(); // this one waits for room, and overtakes the others
    find(&mut at_b, |e| matches!(e, Event::Published { urgent: true, .. }).then_some(())).await;
}

/// Ben is right next to Ada and stops answering. Does her other neighbour learn that she writes to him?
#[tokio::test]
async fn only_a_wide_search_shows_the_addressee_to_others() {
    /// Joins two messengers. `pass` sees every frame from a to b, and says whether it arrives.
    fn connect(a: &Messenger, b: &Messenger, mut pass: impl FnMut(&[u8]) -> bool + Send + 'static) {
        let (a, b) = (a.link_up(true, 185).unwrap(), b.link_up(false, 185).unwrap());
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    frame = a.next_frame() => match frame {
                        Some(f) if pass(&f) => b.receive(&f),
                        Some(_) => {}
                        None => return,
                    },
                    frame = b.next_frame() => match frame {
                        Some(f) => a.receive(&f),
                        None => return,
                    },
                }
            }
        });
    }
    async fn seen(wide: bool) -> bool {
        let folder = Folder::new();
        let a = Messenger::new(Identity::new().unwrap(), "Ada", Options { wide, ..folder.options() }).unwrap();
        let (b, c) = (folder.mesh("Ben"), folder.mesh("Cleo"));
        let (quiet, seen) = (Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false)));
        let (stop, found, address) = (quiet.clone(), seen.clone(), b.id().to_string());
        connect(&a, &b, move |_| !stop.load(Relaxed));
        connect(&a, &c, move |frame| {
            let to: String = frame.iter().skip(23).take(16).map(|byte| format!("{byte:02x}")).collect();
            found.fetch_or(to == address, Relaxed);
            true
        });
        soon(a.wait_for_peer("Cleo")).await.unwrap();
        soon(a.send(&b.id(), "Hello").unwrap().delivered()).await.unwrap(); // from now on they have a session
        seen.store(false, Relaxed);
        quiet.store(true, Relaxed);
        let mut question = Content::from("Are you there?");
        question.timeout = Some(Duration::from_secs(4));
        let end = soon(a.send(&b.id(), question).unwrap().delivered()).await;
        assert!(matches!(end, Err(Error::NotDelivered(Reason::Timeout))), "{end:?}");
        seen.load(Relaxed)
    }
    assert_eq!(tokio::join!(seen(false), seen(true)), (false, true));
}

#[tokio::test]
async fn positions_and_datagrams() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    local::connect(&a, &b).unwrap();
    let mut at_b = b.events();
    soon(a.wait_for_peer("Ben")).await.unwrap();

    let here = Fix { latitude: -33.8567844, longitude: 151.2152967, accuracy: 6.5, age: Duration::from_secs(2) };
    let position = Position { fix: Some(here), signal: Some(-61), stopped: false };
    a.send_position(&b.id(), &position).unwrap(); // the first one may only set up encryption
    let repeat = async {
        loop {
            sleep(Duration::from_millis(100)).await;
            a.send_position(&b.id(), &position).unwrap();
        }
    };
    let arrived = find(&mut at_b, |e| if let Event::Position { position, .. } = e { Some(position) } else { None });
    let got = tokio::select! { p = arrived => p, () = repeat => unreachable!() };
    let fix = got.fix.unwrap();
    assert!((fix.latitude - here.latitude).abs() < 1e-6 && (fix.longitude - here.longitude).abs() < 1e-6);
    assert_eq!((fix.accuracy, fix.age, got.signal, got.stopped), (6.5, here.age, Some(-61), false));

    a.datagram(&b.id(), b"raw", false).unwrap();
    assert_eq!(find(&mut at_b, |e| if let Event::Datagram { data, .. } = e { Some(data) } else { None }).await, b"raw");

    let (metres, degrees) =
        Place { latitude: 0.0, longitude: 0.0, ..Place::default() }.fix().direction(&Fix { latitude: 0.0, longitude: 1.0, ..here });
    assert!((metres - 111_195.0).abs() < 1.0 && (degrees - 90.0).abs() < 1e-9);
}

#[tokio::test]
async fn over_a_byte_stream_and_stopping() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    let ((read_a, write_b), (read_b, write_a)) = (tokio::io::simplex(1024), tokio::io::simplex(1024));
    let ends = {
        let (a, b) = (a.clone(), b.clone());
        (
            tokio::spawn(async move { local::over_stream(&a, read_a, write_a, true).await }),
            tokio::spawn(async move { local::over_stream(&b, read_b, write_b, false).await }),
        )
    };
    let mut at_b = b.events();
    soon(a.send(&b.id(), "through the pipe").unwrap().delivered()).await.unwrap();
    assert_eq!(message(&mut at_b).await.text().unwrap(), "through the pipe");

    let unfinished = a.send(&Identity::new().unwrap().id(), "too late").unwrap();
    soon(a.stop()).await;
    assert!(matches!(unfinished.delivered().await, Err(Error::Stopped)));
    assert!(matches!(a.send(&b.id(), "stopped"), Err(Error::Stopped)));
    assert!(soon(ends.0).await.unwrap().is_ok() && soon(ends.1).await.unwrap().is_ok());
    assert_eq!((a.stats().links, b.stats().links), (0, 0));
}

/// Both sides open a connection at the same time. One of the two goes, whoever opened it, and nothing is lost.
#[tokio::test]
async fn of_two_connections_one_is_closed() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    local::connect(&a, &b).unwrap();
    local::connect(&b, &a).unwrap();
    let mut at_b = b.events();
    let data = noise(200_000);
    soon(a.send(&b.id(), data.clone()).unwrap().delivered()).await.unwrap();
    assert_eq!(message(&mut at_b).await.data(), Some(&data[..]));
    soon(async {
        while (a.stats().links, b.stats().links) != (1, 1) {
            sleep(Duration::from_millis(50)).await;
        }
    })
    .await;
    soon(b.send(&a.id(), "still here").unwrap().delivered()).await.unwrap();
}

#[tokio::test]
async fn a_neighbour_with_release_0_1() {
    let folder = Folder::new();
    let a = folder.mesh("Ada");
    let mut events = a.events();
    let link = a.link_up(true, 185).unwrap();
    let mut announcement = vec![0xC0; 1]; // a frame that holds a whole packet
    announcement.push(0x11); // version 1, an announcement
    announcement.extend(noise(170));
    link.receive(&announcement);
    let version = |e| if let Event::OtherVersion { version } = e { Some(version) } else { None };
    assert_eq!(find(&mut events, version).await, 1);
    assert!(!link.is_closed() && a.peers().is_empty());
    assert_eq!(a.publish("chat/public", "hello").unwrap().passed_to, 0); // it could not read this
}

#[tokio::test]
async fn stops_when_the_last_handle_is_dropped() {
    let folder = Folder::new();
    let a = folder.mesh("Ada");
    let mut events = a.events();
    drop(a);
    assert!(soon(events.next()).await.is_none());
}

#[test]
fn identity_file() {
    let folder = Folder::new();
    let path = folder.0.join("new/identity");
    let me = Identity::load(&path).unwrap();
    assert_eq!(Identity::load(&path).unwrap().id(), me.id());
    #[cfg(unix)]
    {
        let mode = |p| std::os::unix::fs::PermissionsExt::mode(&fs::metadata(p).unwrap().permissions()) & 0o777;
        assert_eq!((mode(path.clone()), mode(folder.0.join("new"))), (0o600, 0o700));
    }
    assert_eq!(format!("{me:?}"), format!("Identity({})", me.id()));
    fs::write(&path, "broken").unwrap();
    assert!(Identity::load(&path).is_err() && fs::read(&path).unwrap() == b"broken");
    assert_eq!(me.id().to_string().to_uppercase().parse::<PeerId>().unwrap(), me.id());
    assert!("12".parse::<PeerId>().is_err() && "+".repeat(32).parse::<PeerId>().is_err());
}

/// Cargo compiles the examples, so what stands in one of them is known to compile.
#[test]
fn all_code_in_the_readme_comes_from_an_example() {
    let plain = |code: &str| code.lines().map(str::trim).collect::<Vec<_>>().join("\n");
    let examples =
        [include_str!("../examples/hello.rs"), include_str!("../examples/ping.rs"), include_str!("../examples/tour.rs")].map(plain);
    // Every second part is a block: its language, and then its code.
    let blocks: Vec<&str> = include_str!("../README.md").split("```").skip(1).step_by(2).collect();
    assert!(blocks.len() > 10);
    for block in blocks {
        assert!(block.lines().all(|l| l.chars().count() <= 68), "too wide for the website:\n{block}");
        if let Some(code) = block.strip_prefix("rust\n") {
            assert!(examples.iter().any(|e| e.contains(plain(code).trim())), "not in an example:\n{code}");
        }
    }
}

/// `cargo test --release -- --ignored --nocapture` prints how fast the library itself is.
#[tokio::test]
#[ignore = "a measurement"]
async fn speed() {
    let folder = Folder::new();
    let (a, b) = (folder.mesh("Ada"), folder.mesh("Ben"));
    local::connect_with(&a, &b, Quality { mtu: 512, ..Quality::default() }).unwrap();
    soon(a.wait_for_peer("Ben")).await.unwrap();
    let start = Instant::now();
    soon(a.send(&b.id(), noise(4 << 20)).unwrap().delivered()).await.unwrap();
    println!("4 MB in {:?}", start.elapsed());
}
