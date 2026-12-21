import BluetoothMessaging
import CoreLocation
import Foundation
import Observation
import UIKit

/// Shares our GPS position with the people we choose, and works out where they are.
@MainActor @Observable
final class Finder: NSObject, CLLocationManagerDelegate {
    struct Theirs { var fix: Position.Fix?; var received = Date(); var signal: Int?; var signalAt = Date.distantPast }
    struct Direction { let distance: Double, bearing: Double, uncertainty: Double
        /// Closer than GPS can tell apart: a direction would be a guess.
        var tooClose: Bool { distance <= uncertainty }
    }

    private(set) var me: CLLocation?
    private(set) var heading: Double?           // degrees from true north; nil without a compass
    private(set) var headingAccuracy = -1.0
    private(set) var denied = false
    private(set) var theirs: [PeerID: Theirs] = [:]
    private(set) var sharing: [PeerID: Date] = [:] // until when
    static let shareFor: TimeInterval = 3600
    /// We call for help: our place goes with it, and watching it keeps the app awake so that it can repeat the call.
    var calling = false {
        didSet { if calling != oldValue { update() } }
    }

    @ObservationIgnored weak var mesh: Messenger?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var locating = 0
    // nil until the manager delivers its initial authorization callback. Reading the
    // status synchronously during a call can stall Bluetooth if locationd is busy.
    @ObservationIgnored private var authorization: CLAuthorizationStatus?
    @ObservationIgnored private var refreshPending = false
    private var allowed: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    // Bluetooth-only chats, the relay map and blocking a stranger need no location service.
    private let makeManager: () -> CLLocationManager
    @ObservationIgnored private lazy var manager: CLLocationManager = {
        let manager = makeManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.headingFilter = 2
        manager.activityType = .fitness
        return manager
    }()

    init(makeManager: @escaping () -> CLLocationManager = { CLLocationManager() }) {
        self.makeManager = makeManager
        super.init()
    }

    /// The compass screen is visible.
    func watch(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        update()
    }
    /// A screen with a map is visible.
    func locate(_ on: Bool) {
        locating += on ? 1 : -1
        update()
    }
    /// One look at where we are, for the distance to a place in a chat. Never asks for permission.
    func refresh() {
        guard me.map({ -$0.timestamp.timeIntervalSinceNow > 60 }) ?? true else { return }
        if authorization == nil {
            refreshPending = true
            _ = manager
        } else if allowed {
            manager.requestLocation()
        }
    }
    func share(with p: PeerID, _ on: Bool) {
        if on {
            sharing[p] = Date().addingTimeInterval(Self.shareFor)
        } else {
            guard sharing.removeValue(forKey: p) != nil else { return }
            try? mesh?.send(Position(stopped: true), to: p)
        }
        update()
        tick()
    }
    func forget(_ p: PeerID) { theirs[p]?.signal = nil }
    func drop(_ p: PeerID) {
        // Forget the peer before ending a share so a final refresh can't echo its signal.
        theirs[p] = nil
        share(with: p, false)
    }

    func received(_ p: Position, from id: PeerID) {
        if p.stopped { theirs[id]?.fix = nil; return }
        var t = theirs[id] ?? Theirs()
        if let f = p.fix { t.fix = f; t.received = Date() }
        if let s = p.signal { t.smooth(s) }
        theirs[id] = t
    }
    func heard(_ id: PeerID, rssi: Int) {
        var t = theirs[id] ?? Theirs()
        t.smooth(rssi)
        theirs[id] = t
    }

    #if targetEnvironment(simulator)
    /// The simulator has no compass.
    func pretend(heading h: Double) { heading = h }
    #endif

    /// Our own position.
    var fix: Position.Fix? {
        me.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, accuracy: max(0, $0.horizontalAccuracy), age: max(0, -$0.timestamp.timeIntervalSinceNow)) }
    }
    func direction(to id: PeerID) -> Direction? { theirs[id]?.fix.flatMap(direction) }
    func direction(to f: Position.Fix) -> Direction? {
        guard let fix else { return nil }
        let d = fix.direction(to: f)
        return Direction(distance: d.distance, bearing: d.bearing, uncertainty: fix.accuracy + f.accuracy)
    }
    /// "1.2 km north-east of you", if we know where we are.
    func words(to p: Place) -> String? {
        direction(to: p.fix).map { $0.tooClose ? "Within \(metres(max($0.uncertainty, 5))) of you" : "\(metres($0.distance)) \(compassPoint($0.bearing)) of you" }
    }
    /// 0 to 4, or nil if nothing was heard lately.
    func bars(_ id: PeerID) -> Int? {
        guard let t = theirs[id], let s = t.signal, Date().timeIntervalSince(t.signalAt) < 15 else { return nil }
        return s > -55 ? 4 : s > -67 ? 3 : s > -78 ? 2 : 1
    }

    private func update() {
        let wanted = watching || !sharing.isEmpty, position = wanted || calling || locating > 0
        mesh?.measuresSignal = wanted
        if wanted && timer == nil {
            timer = .scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        } else if !wanted { timer?.invalidate(); timer = nil }
        guard let authorization else {
            if position { _ = manager }
            return
        }
        if position && authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
        if position && allowed {
            // Keeps working with the phone in a pocket while sharing or calling; iOS shows its location indicator.
            manager.allowsBackgroundLocationUpdates = !sharing.isEmpty || calling
            manager.pausesLocationUpdatesAutomatically = !calling
            manager.startUpdatingLocation()
        } else { manager.stopUpdatingLocation() }
        if watching && CLLocationManager.headingAvailable() { manager.startUpdatingHeading() } else { manager.stopUpdatingHeading() }
    }
    private func tick() {
        for (p, until) in sharing where until < Date() { share(with: p, false) }
        guard let mesh else { return }
        for p in sharing.keys { try? mesh.send(Position(fix: fix, signal: theirs[p]?.fresh), to: p) }
        // Tell people who share with us how well we hear them, without giving away where we are.
        for (p, t) in theirs where sharing[p] == nil && t.fix != nil {
            if let s = t.fresh, Date().timeIntervalSince(t.received) < 30 { try? mesh.send(Position(signal: s), to: p) }
        }
        guard watching, authorization != nil else { return }
        switch UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.interfaceOrientation {
        case .landscapeLeft: manager.headingOrientation = .landscapeRight
        case .landscapeRight: manager.headingOrientation = .landscapeLeft
        case .portraitUpsideDown: manager.headingOrientation = .portraitUpsideDown
        default: manager.headingOrientation = .portrait
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let last = l.last, last.horizontalAccuracy >= 0 else { return }
        Task { @MainActor in
            guard self.allowed else { return }
            self.me = last
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        Task { @MainActor in
            self.heading = h.headingAccuracy < 0 ? nil : h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
            self.headingAccuracy = h.headingAccuracy
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            self.authorization = s
            self.denied = s == .denied || s == .restricted
            if !self.allowed { self.me = nil }
            self.update()
            if self.refreshPending {
                self.refreshPending = false
                self.refresh()
            }
        }
    }
}

extension Finder.Theirs {
    /// Readings jump by 10 dB from one second to the next; a moving average shows the trend.
    mutating func smooth(_ s: Int) {
        signal = signal.map { Date().timeIntervalSince(signalAt) < 15 ? Int((Double($0) * 0.6 + Double(s) * 0.4).rounded()) : s } ?? s
        signalAt = Date()
    }
    var fresh: Int? { Date().timeIntervalSince(signalAt) < 10 ? signal : nil }
}
