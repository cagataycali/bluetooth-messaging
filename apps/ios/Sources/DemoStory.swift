#if targetEnvironment(simulator)
import BluetoothMessaging
import Foundation

protocol Demo { func start() }

/// An evening without power, for pictures of the app. The people are made up, but everything goes through the mesh as it would
/// between real phones. `-story YES` starts it, `-storyPhoto <file>` is the photo that Ben sends, and the UI test testPictures
/// plays the part of Ada, who holds this phone. Add -concert YES for an everyday conversation
/// with Kim, who is only reachable through another phone.
final class DemoStory: Demo {
    private let app: LoopbackTransport, me: PeerID, finder: Finder
    private var people: [String: (mesh: Messenger, air: LoopbackTransport)] = [:]
    /// Four in our own range, and eight who are reached through others.
    private static let links = [("Ada", "Ben"), ("Ada", "Grace"), ("Ada", "Nora"), ("Ada", "Omar"), ("Ben", "Emma"), ("Ben", "Hugo"), ("Grace", "Ines"), ("Grace", "Jonas"),
                                ("Nora", "Kim"), ("Nora", "Lena"), ("Omar", "Milo"), ("Hugo", "Rosa"), ("Emma", "Ines"), ("Ben", "Omar"), ("Lena", "Jonas")]
    /// Metres north and east of us. Ben waits at the school gate.
    private static let places = ["Ben": (318.0, 318.0), "Nora": (-35, -60), "Omar": (150, -190)]

    init(joining app: LoopbackTransport, of me: PeerID, finder: Finder) {
        (self.app, self.me, self.finder) = (app, me, finder)
        for (i, name) in Set(Self.links.flatMap { [$0.0, $0.1] }).subtracting(["Ada"]).sorted().enumerated() {
            let air = LoopbackTransport()
            guard let id = Identity(seed: Data(repeating: UInt8(i + 101), count: 32)), let mesh = try? Messenger(identity: id, name: name, transport: air) else { continue }
            people[name] = (mesh, air)
        }
    }
    func start() {
        for p in people.values { p.mesh.start() }
        for (a, b) in Self.links { if let b = people[b]?.air { LoopbackTransport.connect(people[a]?.air ?? app, b) } }
        let concert = UserDefaults.standard.bool(forKey: "concert")
        for (name, p) in people where name != (concert ? "Kim" : "Ben") {
            Task.detached { for await _ in p.mesh.events {} }
        }
        if concert {
            Task.detached { await self.atConcert() }
            return
        }
        Task { @MainActor in finder.pretend(heading: 41) }
        for (name, metres) in Self.places {
            guard let mesh = people[name]?.mesh else { continue }
            Task.detached { [me, finder] in
                while !Task.isCancelled {
                    if let here = await finder.fix { try? mesh.send(Position(fix: Self.moved(here, metres, accuracy: 6), signal: -61), to: me) }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        Task.detached { await self.tell() }
    }
    private func atConcert() async {
        guard let kim = people["Kim"]?.mesh else { return }
        try? await Task.sleep(for: .seconds(3))
        _ = try? people["Nora"]?.mesh.send(text: "I saved you a spot on the lawn.", to: me)
        _ = try? people["Jonas"]?.mesh.publish(Data("What time does the music start?".utf8), topic: AppModel.publicTopic)
        try? await Task.sleep(for: .seconds(1))
        _ = try? people["Grace"]?.mesh.publish(Data("First band is on at 8!".utf8), topic: AppModel.publicTopic)
        _ = try? kim.send(text: "Just got here! Where should we meet?", to: me)
        if let scene = UserDefaults.standard.string(forKey: "gallery"),
           ["wrist", "meetup", "messages"].contains(scene) {
            await meetup(with: kim, scene: scene)
            return
        }
        for await event in kim.events {
            if case .message(let m) = event, m.from == me, m.text == RelayDemo.question {
                _ = try? kim.send(text: RelayDemo.reply, to: me)
            }
        }
    }

    /// App Store pictures, on a fresh simulator. Both directions use the same
    /// messenger and the same relay as testConcert, with no keyboard in the shot.
    @MainActor private func meetup(with kim: Messenger, scene: String) async {
        let model = AppModel.shared
        let id = kim.localID.hex
        for _ in 0..<50 where model.conversation(id)?.messages.last?.text == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let peer = model.peers[kim.localID] else { return }
        model.open(peer)
        let messages = [
            (true, RelayDemo.question), (false, RelayDemo.reply),
            (true, "We’re on the left, under the yellow flags."),
            (false, "I see them! I’m grabbing lemonade on the way. Want one?"),
            (true, "Yes please 🍋"), (true, "One for Nora too?"),
            (false, "You got it. Two lemonades!"),
        ]
        let count = scene == "wrist" ? 2 : scene == "meetup" ? 5 : messages.count
        for (mine, text) in messages.prefix(count) {
            let count = model.conversation(id)?.messages.count ?? 0
            if mine { _ = model.send(text: text, to: id) }
            else { _ = try? kim.send(text: text, to: me) }
            for _ in 0..<40 where model.conversation(id)?.messages.count == count {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? await Task.sleep(for: .milliseconds(220))
        }
    }
    private func tell() async {
        guard let ben = people["Ben"]?.mesh else { return }
        try? await Task.sleep(for: .seconds(3))
        _ = try? people["Nora"]?.mesh.send(text: "Can you bring batteries?", to: me)
        _ = try? people["Jonas"]?.mesh.publish(Data("Does anybody have a camping stove?".utf8), topic: AppModel.publicTopic)
        try? await Task.sleep(for: .seconds(1))
        _ = try? people["Grace"]?.mesh.publish(Data("The pharmacy on the corner is open".utf8), topic: AppModel.publicTopic)
        _ = try? ben.send(text: "Are you all right?", to: me)
        var answered = false
        for await e in ben.events {
            switch e {
            case .message(let m) where m.from == me && !answered:
                answered = true
                try? await Task.sleep(for: .seconds(1))
                _ = try? ben.send(text: "We have water at the school", to: me)
                if let photo = UserDefaults.standard.string(forKey: "storyPhoto") {
                    try? await Task.sleep(for: .seconds(1))
                    _ = try? ben.send(file: URL(fileURLWithPath: photo), kind: .image, mime: "image/jpeg", name: "photo.jpg", to: me)
                }
                try? await Task.sleep(for: .seconds(2))
                if let here = await finder.fix, let gate = Self.places["Ben"].map({ Self.moved(here, $0, accuracy: 8) }) {
                    _ = try? ben.send(text: Place(latitude: gate.latitude, longitude: gate.longitude, accuracy: gate.accuracy, label: "School gate").uri, to: me)
                }
            case .stream(let from, let p) where p.codec == .opus && p.flags.contains(.end): talk(to: from)
            default: break
            }
        }
    }
    private var talking = false
    private func talk(to p: PeerID) {
        guard !talking, let ben = people["Ben"]?.mesh else { return } // the last packet comes three times
        talking = true
        Task.detached {
            try? await Task.sleep(for: .seconds(1))
            let t = Transmission(video: false) { try ben.send($0, to: p) }, tone = Tone()
            _ = tone.start(t.add)
            try? await Task.sleep(for: .seconds(10))
            tone.stop()
            t.finish()
            self.talking = false
        }
    }
    private static func moved(_ f: Position.Fix, _ metres: (Double, Double), accuracy: Double) -> Position.Fix {
        .init(latitude: f.latitude + metres.0 / 111_200, longitude: f.longitude + metres.1 / (111_200 * cos(f.latitude * .pi / 180)), accuracy: accuracy)
    }
}
#endif
