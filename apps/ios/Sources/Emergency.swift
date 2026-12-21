import BluetoothMessaging
import Foundation
import Observation
import UIKit

/// Calls for help and "I am safe": our own, and those of others. Says only what is known, and answers only when a person presses something.
@MainActor @Observable
final class Emergency {
    struct Answer: Codable, Hashable, Identifiable {
        let person: PeerID; let name: String; let kind: HelpAnswer.Kind; let minutes: Int?; var date = Date()
        var id: String { person.hex + "\(kind.rawValue)" }
        var words: String {
            let time = date.formatted(date: .omitted, time: .shortened)
            switch kind {
            case .read: return "\(name) has read it, \(time)"
            case .onTheWay: return "\(name) is on the way" + (minutes.map { ", about \($0) minutes" } ?? "") + ", \(time)"
            case .arrived: return "\(name) has arrived, \(time)"
            case .toldEmergencyServices: return "\(name) told the emergency services, \(time)"
            }
        }
    }
    /// Our own call, until it has ended and others know.
    struct Mine: Codable {
        var call: HelpCall
        let practice: Bool, started: Date, firstCounter: UInt16
        var ended: Date?
        var due = Date()
        var phones: Int?, sent: Date?   // the last time that somebody was there to take it
        var waiting = true              // nobody was there the last time
        var placeAt: Date?, toldBattery = false
        var answers: [Answer] = []
    }
    /// The call of somebody else.
    struct Call: Codable, Identifiable {
        let person: PeerID
        var name: String, call: HelpCall, practice: Bool
        var heard = Date(), over = false
        var firstCounter: UInt16? // absent in calls saved by an older app
        var answers: [Answer] = [], mine: [HelpAnswer.Kind] = []
        var id: String { person.hex }
        func accepts(_ counter: UInt16) -> Bool {
            !over && Date().timeIntervalSince(heard) < 72 * 3600 &&
                Emergency.includes(counter, from: firstCounter ?? call.counter, through: call.counter)
        }
        /// The next message did not come, although it was announced.
        func silent(_ now: Date) -> Bool { !over && now.timeIntervalSince(heard) > call.next + 60 }
    }
    struct Safe: Codable { var notice: SafeNotice; var phones: Int?; var sent: Date?; var given: Set<PeerID> = [] }
    private struct Unsent: Codable { let answer: HelpAnswer }
    /// Updates increment a 16-bit counter and can wrap from 65535 to zero.
    nonisolated static func includes(_ counter: UInt16, from start: UInt16, through last: UInt16) -> Bool {
        Int16(bitPattern: counter &- start) >= 0 && Int16(bitPattern: last &- counter) >= 0
    }
    private struct Stored: Codable {
        var mine: Mine?, calls: [Call] = [], safe: Safe?, hidden: [PeerID: String] = [:], counter: UInt16 = 0
        var unsent: [Unsent] = [], safeSeen: [PeerID: Date] = [:], loud: [PeerID: Loud] = [:]
    }
    struct Loud: Codable { let date: Date; let practice: Bool }

    private var stored = Stored()
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var editing: Task<Void, Never>?
    private static let file = Files.root.appendingPathComponent("emergency.json")

    /// Our own call while it runs.
    var mine: Mine? { stored.mine.flatMap { $0.ended == nil ? $0 : nil } }
    var safe: Safe? { stored.safe }
    var hidden: [PeerID: String] { stored.hidden }
    /// Newest first. Calls that are over stay for an hour, others for three days after the last message.
    var calls: [Call] {
        stored.calls.filter { Date().timeIntervalSince($0.heard) < ($0.over ? 3600 : 72 * 3600) }.sorted { ($0.over ? 1 : 0, $1.heard) < ($1.over ? 1 : 0, $0.heard) }
    }
    func call(of p: PeerID) -> Call? { stored.calls.first { $0.person == p } }

    /// After a restart of the app our own call goes on.
    func load() {
        if let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Stored.self, from: d) { stored = s }
        if stored.mine != nil { stored.mine!.waiting = true }
        model?.finder.calling = mine != nil
        plan()
    }
    private func save() {
        guard model?.mesh != nil, let d = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: Files.root, withIntermediateDirectories: true)
        try? d.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Our own call

    /// A real call may take the place of a practice that is running, but not the other way round.
    func callForHelp(practice: Bool) {
        if practice && mine?.practice == false { return }
        editing?.cancel()
        UIDevice.current.isBatteryMonitoringEnabled = true
        model?.finder.calling = true
        let c = HelpCall(kind: practice ? .practice : .call, since: Date(), counter: stored.counter &+ 1, language: Locale.current.language.languageCode?.identifier ?? "")
        stored.mine = Mine(call: c, practice: practice, started: Date(), firstCounter: c.counter)
        transmit()
    }
    /// What is wrong, how many people and so on. Goes out as one update when the person stops for two seconds.
    func edit(_ change: (inout HelpCall) -> Void) {
        guard mine != nil else { return }
        change(&stored.mine!.call)
        save()
        editing?.cancel()
        editing = Task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { transmit() } }
    }
    func endCall() {
        guard mine != nil else { return }
        editing?.cancel()
        stored.mine!.ended = Date()
        model?.finder.calling = false
        transmit()
    }
    private func transmit() {
        guard var m = stored.mine, let model, model.mesh != nil else { return }
        let now = Date(), level = UIDevice.current.batteryLevel, start = m.ended ?? m.started
        m.call.battery = level < 0 ? nil : Int((level * 100).rounded())
        m.call.next = HelpCall.pause(after: now.timeIntervalSince(start), battery: m.call.battery)
        m.due = now.addingTimeInterval(m.call.next)
        // Not every wobble of the GPS is a new place.
        if let f = model.finder.fix, f.age < 120 {
            if let old = m.call.place, f.direction(to: old).distance < 25, f.accuracy > old.accuracy / 2 {} else { m.call.place = f; m.placeAt = now.addingTimeInterval(-f.age) }
        }
        if let at = m.placeAt { m.call.place?.age = now.timeIntervalSince(at) }
        stored.counter &+= 1
        m.call.counter = stored.counter
        let last = !m.practice && !m.toldBattery && (m.call.battery ?? 100) <= 5
        m.call.kind = m.ended != nil ? .over : m.practice ? .practice : last ? .batteryEmpty : m.sent == nil ? .call : .update
        m.waiting = true
        stored.mine = m
        let counter = stored.counter
        // There is little room for urgent messages, and practice must not take it away from a real call.
        model.publish(m.call.encoded, topic: HelpCall.topic, urgent: !m.practice) { [weak self] phones in
            guard let self, stored.mine?.call.counter == counter else { return } // a newer one is on its way
            stored.mine!.phones = phones
            stored.mine!.sent = Date()
            stored.mine!.waiting = false
            if last { stored.mine!.toldBattery = true }
            save()
        }
        // The end is said three times, or once as soon as somebody is there.
        if let m = stored.mine, let ended = m.ended, now.timeIntervalSince(ended) >= 29, !m.waiting { stored.mine = nil }
        save()
        plan()
    }
    private func plan() {
        timer?.cancel()
        guard let m = stored.mine else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(max(0.1, m.due.timeIntervalSinceNow)))
            if !Task.isCancelled { transmit() }
        }
    }
    /// Our timer stands still while iOS suspends the app, so everything that wakes us looks at the clock.
    func tick() { if let m = stored.mine, m.due < Date().addingTimeInterval(-1) { transmit() } }

    // MARK: I am safe

    func iAmSafe(practice: Bool, withPlace: Bool) {
        let level = UIDevice.current.batteryLevel
        stored.safe = Safe(notice: SafeNotice(battery: level < 0 ? nil : Int((level * 100).rounded()), practice: practice, place: withPlace ? model?.finder.fix : nil,
                                              language: Locale.current.language.languageCode?.identifier ?? ""))
        tell()
    }
    private func tell() {
        guard let s = stored.safe else { return }
        model?.publish(s.notice.encoded, topic: SafeNotice.topic) { [weak self] phones in
            guard let self, stored.safe?.notice.time == s.notice.time else { return }
            stored.safe!.phones = max(stored.safe!.phones ?? 0, phones)
            stored.safe!.sent = Date()
            stored.safe!.given.formUnion(model?.mesh?.neighbors() ?? [])
            save()
        }
        save()
    }

    /// Somebody came into range a moment ago: give them what they could not get before.
    func met() {
        guard let mesh = model?.mesh else { return }
        let there = mesh.neighbors()
        if there.isEmpty { return }
        if let m = stored.mine, m.waiting || (m.sent.map { Date().timeIntervalSince($0) > 20 } ?? true) { transmit() }
        if let s = stored.safe, let t = s.notice.time, Date().timeIntervalSince(t) < (s.notice.practice ? 3600 : 72 * 3600),
           !s.given.isSuperset(of: there), s.sent.map({ Date().timeIntervalSince($0) > 60 }) ?? true { tell() }
        let calls = stored.calls
        stored.unsent.removeAll { a in
            !calls.contains { $0.person == a.answer.caller && $0.accepts(a.answer.counter) }
        }
        for a in stored.unsent { publish(a.answer) }
    }

    // MARK: Others

    /// Forgets the calls and answers of somebody who was blocked.
    func drop(_ p: PeerID) {
        stored.calls.removeAll { $0.person == p }
        stored.unsent.removeAll { $0.answer.caller == p }
        stored.mine?.answers.removeAll { $0.person == p }
        save()
    }
    func received(_ topic: String, _ data: Data, from p: PeerID, name: String) {
        guard p != model?.id, stored.hidden[p] == nil else { return }
        switch topic {
        case HelpCall.topic: if let c = HelpCall(data) { received(c, from: p, name: name) }
        case HelpAnswer.topic: if let a = HelpAnswer(data) { received(a, from: p, name: name) }
        case SafeNotice.topic: if let s = SafeNotice(data) { received(s, from: p, name: name) }
        default: break
        }
    }
    /// One caller makes one sound in an hour, but practice never takes the sound from a real call.
    static func isLoud(practice: Bool, last: Loud?, now: Date = Date()) -> Bool {
        guard let last, now.timeIntervalSince(last.date) < 3600 else { return true }
        return last.practice && !practice
    }
    private func received(_ c: HelpCall, from p: PeerID, name: String) {
        let i = stored.calls.firstIndex { $0.person == p }, old = i.map { stored.calls[$0] }
        guard c.counts(after: old?.call, ended: old?.over ?? false) else { return }
        if c.kind == .over, let i {
            stored.unsent.removeAll { $0.answer.caller == p }
            stored.calls[i].over = true
            stored.calls[i].heard = Date()
            stored.calls[i].call.counter = c.counter
            announce(stored.calls[i], loud: false)
            return save()
        }
        var call = Call(person: p, name: name, call: c, practice: c.kind == .practice, firstCounter: c.counter)
        if let old, !old.over, old.practice == call.practice, old.call.since == c.since,
           Date().timeIntervalSince(old.heard) < 72 * 3600 {
            call.firstCounter = old.firstCounter ?? old.call.counter
            call.answers = old.answers
            call.mine = old.mine
        } else {
            stored.unsent.removeAll { $0.answer.caller == p }
        }
        if let i { stored.calls[i] = call } else { stored.calls.append(call) }
        let loud = Self.isLoud(practice: call.practice, last: stored.loud[p])
        if loud { stored.loud[p] = Loud(date: Date(), practice: call.practice) }
        model?.finder.refresh()
        announce(call, loud: loud)
        save()
    }
    private func announce(_ c: Call, loud: Bool) {
        let title = (c.practice ? "Practice: " : "") + (c.over ? "\(c.name) ended the call" : "\(c.name) needs help")
        model?.notify(title, c.over ? "" : describe(c), "sos:" + c.person.hex, id: "sos:" + c.person.hex, loud: loud, urgent: !c.practice && !c.over)
    }
    /// "Trapped, hurt. 3 people. 190 m north-east"
    func describe(_ c: Call) -> String {
        [c.call.needs.words, c.call.people.map { $0 == 1 ? "1 person" : "\($0) people" }, direction(to: c)].compactMap { $0 }.joined(separator: ". ")
    }
    func direction(to c: Call) -> String? { c.call.place.flatMap { model?.finder.words(to: Place(latitude: $0.latitude, longitude: $0.longitude, accuracy: $0.accuracy)) } }

    private func received(_ a: HelpAnswer, from p: PeerID, name: String) {
        let answer = Answer(person: p, name: name, kind: a.kind, minutes: a.minutes)
        if a.caller == model?.id {
            // Only for this call, not for an earlier one.
            guard let m = mine, Self.includes(a.counter, from: m.firstCounter, through: m.call.counter) else { return }
            stored.mine!.answers.removeAll { $0.id == answer.id }
            stored.mine!.answers.append(answer)
            if let model, !(model.active && model.route == .home) { // that screen shows it already
                model.notify((m.practice ? "Practice: " : "") + answer.words, "", "sos", id: "answer:" + answer.id, loud: true)
            }
        } else if let i = stored.calls.firstIndex(where: { $0.person == a.caller && $0.accepts(a.counter) }) {
            stored.calls[i].answers.removeAll { $0.id == answer.id }
            stored.calls[i].answers.append(answer)
        }
        save()
    }
    /// A person pressed a button.
    func answer(_ p: PeerID, _ kind: HelpAnswer.Kind) {
        guard let i = stored.calls.firstIndex(where: { $0.person == p }), !stored.calls[i].mine.contains(kind) else { return }
        guard stored.calls[i].accepts(stored.calls[i].call.counter) else { return }
        stored.calls[i].mine.append(kind)
        let a = HelpAnswer(kind: kind, caller: p, counter: stored.calls[i].call.counter)
        stored.unsent.append(Unsent(answer: a))
        publish(a)
        save()
    }
    /// With nobody in range it waits, and goes out when somebody comes.
    private func publish(_ a: HelpAnswer) {
        model?.publish(a.encoded, topic: HelpAnswer.topic) { [weak self] _ in
            self?.stored.unsent.removeAll { $0.answer == a }
            self?.save()
        }
    }
    func isWaiting(_ kind: HelpAnswer.Kind, to p: PeerID) -> Bool { stored.unsent.contains { $0.answer.caller == p && $0.answer.kind == kind } }
    func hide(_ p: PeerID) {
        stored.hidden[p] = call(of: p)?.name ?? "Unknown"
        stored.unsent.removeAll { $0.answer.caller == p }
        stored.calls.removeAll { $0.person == p }
        model?.forgetNotification("sos:" + p.hex)
        save()
    }
    func showHidden() { stored.hidden = [:]; save() }

    /// Shown to those who have a chat with the sender.
    private func received(_ s: SafeNotice, from p: PeerID, name: String) {
        let time = s.time ?? Date()
        if let seen = stored.safeSeen[p], time <= seen { return }
        guard let model, model.conversation(p.hex) != nil else { return }
        stored.safeSeen[p] = time
        model.safe(s, from: p, name: name)
        save()
    }
}

extension HelpCall.Needs {
    static let all: [(HelpCall.Needs, String, String)] = [
        (.hurt, "Hurt", "bandage.fill"), (.trapped, "Trapped", "door.left.hand.closed"), (.fire, "Fire or danger", "flame.fill"), (.waterOrFood, "Water or food", "waterbottle.fill"),
        (.medicine, "Medicine", "pills.fill"), (.cannotWalk, "Cannot walk", "figure.fall"), (.childAlone, "Child alone", "figure.child"), (.other, "Something else", "ellipsis"),
    ]
    var words: String? {
        let w = Self.all.filter { contains($0.0) }.map(\.1)
        return w.isEmpty ? nil : w.enumerated().map { $0 == 0 ? $1 : $1.lowercased() }.joined(separator: ", ")
    }
}
/// "Ground floor", "Floor 3", "Basement 1"
func floorName(_ n: Int) -> String { n == 0 ? "Ground floor" : n > 0 ? "Floor \(n)" : "Basement \(-n)" }
