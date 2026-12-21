#if targetEnvironment(simulator)
import BluetoothMessaging
import CoreText
import Foundation

/// The simulator has no Bluetooth, so peers inside this process stand in: one nearby, one behind it. They answer
/// what they get in kind. The launch argument `-people 60` adds that many more devices behind and between them, and
/// `-places 12` lets the nearby one send that many places, for a long chat.
final class DemoPeers: Demo {
    private let app: LoopbackTransport, me: PeerID, finder: Finder
    private let near = LoopbackTransport(), far = LoopbackTransport()
    private let a: Messenger, b: Messenger
    private let program = UserDefaults.standard.bool(forKey: "program")
    private let festival = UserDefaults.standard.string(forKey: "gallery") == "festival"
    private var voiceImage: String?
    private var awaitingImage: String?
    private var lastVoice: String?
    private var crowd: [(Messenger, LoopbackTransport)] = []

    init?(joining app: LoopbackTransport, of me: PeerID, finder: Finder) {
        self.app = app
        self.me = me
        self.finder = finder
        guard let a = try? Messenger(identity: Self.identity(1), name: festival ? "Nora" : "Demo: next to you", transport: near),
              let b = try? Messenger(identity: Self.identity(2), name: festival ? "Tin Station" : "Demo: one hop away", transport: far) else { return nil }
        self.a = a
        self.b = b
    }
    /// Always the same people, so that chats with them continue after a restart.
    private static func identity(_ n: UInt8) -> Identity { Identity(seed: Data(repeating: n, count: 32))! }
    func start() {
        for m in [a, b] {
            m.start()
            try? m.subscribe(Live.topic)
            try? m.subscribe(AppModel.publicTopic)
            try? m.subscribe(HelpCall.topic)
            Task.detached { [finder] in // pretend to share a position about 200 and 700 metres from here
                while !Task.isCancelled {
                    let here = await finder.me?.coordinate, offset = m === self.a ? (0.0014, 0.0012) : (-0.0041, 0.0062)
                    if let here {
                        try? m.send(Position(fix: .init(latitude: here.latitude + offset.0, longitude: here.longitude + offset.1, accuracy: 6),
                                             signal: m === self.a ? -58 : nil), to: self.me)
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            Task.detached { for await e in m.events { await self.answer(e, as: m) } }
        }
        LoopbackTransport.connect(app, near)
        LoopbackTransport.connect(near, far)
        addCrowd(UserDefaults.standard.integer(forKey: "people"))
        if UserDefaults.standard.bool(forKey: "emergency") { practise() }
    }
    private func answer(_ e: MeshEvent, as m: Messenger) async {
        switch e {
        case .peerUp(let p) where m === a && p.id == me:
            let places = UserDefaults.standard.integer(forKey: "places")
            let texts = (0..<places).map { Place(latitude: 37.33 + Double($0 % 2) / 2, longitude: -122 - Double($0) / 200, accuracy: 25, label: "Meeting point \($0 + 1)").uri }
            for t in texts + (places > 0 ? ["Hello", "That was the last one"] : []) {
                _ = try? m.send(text: t, to: me)
                try? await Task.sleep(for: .milliseconds(50)) // so that they arrive in this order
            }
        case .peerUp(let peer) where program && m === b && peer.id == me:
            // -program YES exercises discovery and live replies one relay away.
            // A device can appear in Start a chat before its signed announcement reaches the phone.
            try? await Task.sleep(for: .milliseconds(UserDefaults.standard.bool(forKey: "programLate") ? 7000 : 350))
            let detail = festival ? "River Nights concert guide" : "Simulated answers, photos and voice"
            let hello = UserDefaults.standard.bool(forKey: "programVoice")
                ? Data(#"{"v":1,"name":"Tin Station","does":"\#(detail)","voice":"openai-opus-v1","camera":"jpeg-v1","captions":"text-v1"}"#.utf8)
                : Data(#"{"v":1,"name":"Tin Station","does":"Offline demo, one relay away"}"#.utf8)
            _ = try? m.publish(hello, topic: "agents/" + m.localID.hex)
        case .message(let msg) where program && m === b && msg.mime == ProgramExchange.mime:
            guard case .data(let data) = msg.payload,
                  let call = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = call["id"] as? String, id.count == 16 else { return }
            let image = (call["jpeg"] as? String).flatMap { Data(base64Encoded: $0) }?.starts(with: [255, 216]) == true
            if call["type"] as? String == "voice-image" && image {
                voiceImage = id
                if awaitingImage == id { await reply(as: m, id: id, image: true, voice: true) }
            } else if call["type"] as? String == "ask" {
                await reply(as: m, id: id, image: image, voice: false, stream: call["live"] as? String == "text-v1")
            }
        case .datagram(let from, let data) where program && m === b && from == me:
            guard data.count > 22, data.starts(with: [66, 84, 77, 86, 2]),
                  let id = String(data: data[6..<22], encoding: .ascii), id != lastVoice,
                  let p = StreamPacket(Data(data.dropFirst(22))), p.codec == .opus, p.flags.contains(.end), p.sequence > 0 else { return }
            let image = data[5] == 1
            if image && voiceImage != id { awaitingImage = id; return }
            await reply(as: m, id: id, image: image, voice: true)
        case .message(let msg):
            if let p = msg.text.flatMap({ Place($0) }) { _ = try? m.send(text: meeting(near: p).uri, to: msg.from) }
            else if let t = msg.text {
                if t == "Call me" { talk(as: m, to: msg.from, after: 2) } else { _ = try? m.send(text: "You said: " + t, to: msg.from) }
            } else if case .file(let u) = msg.payload {
                _ = try? m.send(file: u, kind: msg.kind, mime: msg.mime, name: msg.name, to: msg.from)
            }
        case .stream(let from, let p) where p.codec == .opus && p.flags.contains(.end): talk(as: m, to: from, after: 1)
        case .stream(let from, let p) where p.codec == .text && p.flags.contains(.start): type("I can see what you type", as: m, to: from)
        case .published(let from, _, Live.topic, let d, _) where m === b && from == me && StreamPacket(d)?.flags.contains(.end) == true:
            talk(as: m, to: nil, after: 1)
        case .published(let from, _, AppModel.publicTopic, let d, _) where m === b && from == me:
            if let p = Place(String(decoding: d, as: UTF8.self)) { _ = try? m.publish(Data(meeting(near: p).uri.utf8), topic: AppModel.publicTopic) }
        case .published(let from, _, HelpCall.topic, let d, _) where from == me:
            if let c = HelpCall(d), c.kind == .practice, let s = c.since { practiseAnswer(c, since: s, as: m) }
        default: break
        }
    }

    private func reply(as m: Messenger, id: String, image: Bool, voice: Bool, stream: Bool = true) async {
        guard let number = UInt16(id.suffix(4), radix: 16) else { return }
        var sound: Transmission?
        let tone = Tone()
        if voice {
            lastVoice = id
            awaitingImage = nil
            voiceImage = nil
            try? await Task.sleep(for: .milliseconds(400))
            let t = Transmission(video: false) { [me] packet in
                try m.datagram(ProgramInfo.voiceDatagram(packet, id: id, photo: image), to: me)
            }
            sound = t
            _ = tone.start(t.add)
        }
        let parts: [String]
        if image, festival {
            parts = voice
                ? ["The first band", " starts at **8 PM**", " on the **Main Stage**.", " Gates open", " at **6:30 PM**."]
                : ["## River Nights\n\n", "It’s a poster for a concert ", "on the **Main Stage**.\n\n",
                   "- **6:30 PM** · Gates open\n", "- **7:15 PM** · Sound check\n", "- **8:00 PM** · First band\n\n",
                   "There’s **an hour and a half** ", "between the gates opening and the first band."]
        } else if voice {
            parts = image ? ["I can hear you", " and see ", "a **yellow ball**", " on the ", "striped background."]
                          : ["Your voice", " came through ", "**one relay**.", " The lab", " closes at six."]
        } else if image {
            parts = ["## In your photo\n\n", "A **yellow ball**", " sits against ", "a striped background.\n\n", "- Color: ", "golden yellow\n", "- Shape: ", "a circle\n\n", "> The stripes ", "run horizontally."]
        } else if UserDefaults.standard.bool(forKey: "programVoice") {
            parts = ["## Tin Station\n\n", "I can help you ", "**explore the lab**", " over Bluetooth.\n\n", "1. Ask when the lab opens.\n", "2. Show me ", "a photo.\n", "3. Hold the mic ", "to speak."]
        } else {
            parts = ["The", " lab", " is", " open", " until", " six", "."]
        }
        if stream {
            var text = ""
            for (n, part) in parts.enumerated() {
                text += part
                let packet = StreamPacket(codec: .text, flags: n == 0 ? .start : [],
                    stream: number, sequence: UInt16(n), data: Data((id + ":0000:" + text).utf8))
                try? m.send(packet, to: me)
                try? await Task.sleep(for: .milliseconds(voice ? 335 : 180))
            }
        }
        tone.stop()
        sound?.finish()
        let answer: [String: Any] = ["v": 1, "type": "answer", "id": id, "path": [m.localID.hex], "text": parts.joined()]
        if let bytes = try? JSONSerialization.data(withJSONObject: answer) {
            _ = try? m.send(bytes, mime: ProgramExchange.mime, to: me)
        }
    }

    /// Known 240 × 320 input for the photo and voice round trip. Draw directly
    /// into the simulated camera so the preview, JPEG and sent image agree.
    static func poster(in c: CGContext) {
        let ink = CGColor(red: 0.04, green: 0.16, blue: 0.22, alpha: 1)
        let paper = CGColor(red: 1, green: 0.95, blue: 0.8, alpha: 1)
        let sun = CGColor(red: 1, green: 0.69, blue: 0.21, alpha: 1)
        c.setFillColor(ink)
        c.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
        c.setFillColor(sun)
        c.fillEllipse(in: CGRect(x: 129, y: 104, width: 88, height: 88))
        for (index, color) in [CGColor(red: 0.97, green: 0.38, blue: 0.25, alpha: 1),
                               CGColor(red: 0.08, green: 0.67, blue: 0.61, alpha: 1), ink].enumerated() {
            let y = CGFloat(154 - index * 26)
            c.setFillColor(color)
            c.move(to: CGPoint(x: 0, y: y))
            c.addCurve(to: CGPoint(x: 240, y: y + 8), control1: CGPoint(x: 90, y: y + 72), control2: CGPoint(x: 150, y: y - 82))
            c.addLine(to: CGPoint(x: 240, y: 0))
            c.addLine(to: .zero)
            c.fillPath()
        }
        func line(_ text: String, _ size: CGFloat, _ y: CGFloat, _ color: CGColor, x: CGFloat = 15) {
            let styled = NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil),
                .init(kCTForegroundColorAttributeName as String): color
            ])
            c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(styled), c)
        }
        line("RIVER", 53, 264, paper)
        line("NIGHTS", 53, 216, paper)
        line("MAIN STAGE", 15, 189, sun)
        for (index, event) in ["Gates open", "Sound check", "First band"].enumerated() {
            let y = CGFloat(67 - 24 * index)
            line(["6:30 PM", "7:15 PM", "8:00 PM"][index], 15, y, sun)
            line(event, 16, y, paper, x: 101)
        }
    }

    private var answered: [ObjectIdentifier: Date] = [:]
    private let lock = NSLock()
    /// Plays a person who reads the call and then sets out. Only for practice.
    private func practiseAnswer(_ c: HelpCall, since: Date, as m: Messenger) {
        let first = lock.withLock { () -> Bool in defer { answered[ObjectIdentifier(m)] = since }; return answered[ObjectIdentifier(m)] != since }
        guard first else { return }
        Task.detached {
            try? await Task.sleep(for: .seconds(m === self.a ? 2 : 4))
            _ = try? m.publish(HelpAnswer(kind: .read, caller: self.me, counter: c.counter).encoded, topic: HelpAnswer.topic)
            guard m === self.a else { return }
            try? await Task.sleep(for: .seconds(3))
            _ = try? m.publish(HelpAnswer(kind: .onTheWay, caller: self.me, counter: c.counter, minutes: 10).encoded, topic: HelpAnswer.topic)
        }
    }
    /// With `-emergency YES` one demo peer calls for help and the other says that it is safe, both as practice.
    private func practise() {
        Task.detached { [finder, a, b] in
            try? await Task.sleep(for: .seconds(4))
            let start = Date()
            var n: UInt16 = 0
            while !Task.isCancelled {
                n += 1
                let here = await finder.me?.coordinate, pause = HelpCall.pause(after: Date().timeIntervalSince(start), battery: 34)
                _ = try? b.publish(HelpCall(kind: .practice, needs: [.hurt, .trapped], people: 2, since: start, counter: n, battery: 34, next: pause,
                                        place: here.map { .init(latitude: $0.latitude - 0.0041, longitude: $0.longitude + 0.0062, accuracy: 12) }, floor: -1, language: "en",
                                        text: "Cellar, left staircase. We are knocking.").encoded, topic: HelpCall.topic)
                if n == 1 { _ = try? a.publish(SafeNotice(battery: 64, practice: true, text: "At the school").encoded, topic: SafeNotice.topic) }
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    private func meeting(near p: Place) -> Place { Place(latitude: p.latitude + 0.0052, longitude: p.longitude + 0.0061, accuracy: 25, label: "Meeting point") }

    private var lastTalk = Date.distantPast
    /// Talks for four seconds: a tone as voice and, to one person, a test picture as video.
    private func talk(as m: Messenger, to p: PeerID?, after wait: Double) {
        if Date().timeIntervalSince(lastTalk) < 3 { return } // the last packet comes three times
        lastTalk = Date()
        Task.detached {
            try? await Task.sleep(for: .seconds(wait))
            let t = Transmission(video: p != nil) { if let p { try m.send($0, to: p) } else { try m.publish($0, topic: Live.topic) } }
            let tone = Tone(), picture = TestPicture()
            _ = tone.start(t.add)
            if p != nil { picture.start(t.add) }
            try? await Task.sleep(for: .seconds(4))
            tone.stop()
            picture.stop()
            t.finish()
        }
    }
    private func type(_ text: String, as m: Messenger, to p: PeerID) {
        Task.detached {
            let stream = UInt16.random(in: 0...UInt16.max)
            for (i, n) in (1...text.count).enumerated() {
                try? m.send(StreamPacket(codec: .text, flags: i == 0 ? .start : [], stream: stream, sequence: UInt16(i), data: Data(text.prefix(n).utf8)), to: p)
                try? await Task.sleep(for: .milliseconds(200))
            }
            try? await Task.sleep(for: .seconds(6))
            for _ in 0..<3 { try? m.send(StreamPacket(codec: .text, flags: .end, stream: stream, sequence: UInt16(text.count)), to: p) }
        }
    }

    private static let names = ["Ada", "Ben", "Chloe", "Dev", "Emma", "Farid", "Grace", "Hugo", "Ines", "Jonas", "Kim", "Lena", "Milo", "Nora", "Omar",
                                "Pia", "Quinn", "Rosa", "Sam", "Tara", "Uma", "Viktor", "Wen", "Yara", "Zoe"]
    /// A web that always looks the same: a few in our own range, everybody else behind one or two others.
    private func addCrowd(_ n: Int) {
        for i in 0..<max(0, n) {
            let t = LoopbackTransport(), name = Self.names[i % Self.names.count] + (i < Self.names.count ? "" : " \(i / Self.names.count + 1)")
            guard let m = try? Messenger(identity: Self.identity(UInt8(clamping: i + 3)), name: name, transport: t) else { continue }
            m.start()
            Task.detached { for await _ in m.events {} }
            if i < 6 { // a group that stands together, and shares that
                Task.detached { [finder] in
                    while !Task.isCancelled {
                        if let here = await finder.me?.coordinate {
                            try? m.send(Position(fix: .init(latitude: here.latitude + 0.0015 + Double(i) * 0.00003, longitude: here.longitude + 0.0011, accuracy: 6)), to: self.me)
                        }
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            }
            let direct = max(3, min(7, n / 6))
            if i < direct { LoopbackTransport.connect(app, t) } else { LoopbackTransport.connect(crowd[(i - direct) / 3].1, t) }
            if i % 4 == 3 { LoopbackTransport.connect(crowd[i - 2].1, t) }
            crowd.append((m, t))
        }
    }
}
#endif
