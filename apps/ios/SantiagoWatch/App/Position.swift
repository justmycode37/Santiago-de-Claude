import CoreLocation
import Observation

/// Where the watch is, asked for only while a page needs it, and no longer than until it is known well enough (`NearFix`): on a watch it costs most of all.
@Observable final class Position: NSObject {
    enum State: Equatable {
        /// Nobody has asked yet, or it was not to be found: `want` looks again.
        case unknown
        case asking
        /// They have said no, or somebody has for them (Screen Time).
        case refused
        /// "Precise Location" is off: what there is is kilometres wide, no place to leave from.
        case imprecise
        case at(CLLocationCoordinate2D, metres: Double)

        static func == (a: State, b: State) -> Bool {
            switch (a, b) {
            case (.unknown, .unknown), (.asking, .asking), (.refused, .refused), (.imprecise, .imprecise): true
            case (.at(let p, let m), .at(let q, let n)): p.latitude == q.latitude && p.longitude == q
                .longitude && m == n
            default: false
            }
        }
    }
    private(set) var state = State.unknown

    @ObservationIgnored private var pages: Set<String> = []
    @ObservationIgnored private var known: CLLocation?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private let manager: CLLocationManager

    init(manager: CLLocationManager) {
        self.manager = manager
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.delegate = self
    }
    override convenience init() {
        self.init(manager: CLLocationManager())
    }

    /// A page that needs it is on show (it asks for the permission the first time), or no longer. Said once more it looks again where what is known is older
    /// than two minutes: a page that is looked at for long, or "Try again".
    /// - Parameter page: who says so, as one page comes before the other has gone. (Two in one file need a name each.)
    func want(_ isWanted: Bool, for page: String = #fileID) {
        if isWanted { pages.insert(page); look() } else if pages.remove(page) != nil, pages.isEmpty { rest() }
    }

    private func look() {
        switch manager.authorizationStatus {
        case .notDetermined:
            say(.asking)
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            guard manager.accuracyAuthorization == .fullAccuracy else { return stop(.imprecise) }
            let now = Date()
            if let last = manager.location, NearFix.isBetter(last, than: known, now: now) { known = last }
            if let known, NearFix.isGood(known, now: now) { say(known) } else { known = nil; say(.asking) }
            guard known.map({ !NearFix.isEnough($0, now: now) }) ?? true, looking == nil else { return }
            manager.startUpdatingLocation()
            looking = Task { [weak self] in
                try? await Task.sleep(for: .seconds(NearFix.looksS))
                if !Task.isCancelled { self?.rest() }
            }
        default: stop(.refused)
        }
    }

    private func take(_ l: CLLocation) {
        let now = Date()
        guard looking != nil, NearFix.isBetter(l, than: known, now: now) else { return }
        known = l
        say(l)
        if NearFix.isEnough(l, now: now) { rest() }
    }

    /// Looks no longer; what is known by now stays.
    private func rest() {
        looking?.cancel()
        looking = nil
        manager.stopUpdatingLocation()
        if state == .asking { say(.unknown) }
    }
    private func stop(_ why: State) {
        rest()
        known = nil
        say(why)
    }
    private func say(_ l: CLLocation) {
        say(.at(l.coordinate, metres: l.horizontalAccuracy))
    }
    /// (only what is new: each time draws the page again)
    private func say(_ new: State) {
        if state != new { state = new }
    }
}

extension Position: CLLocationManagerDelegate {
    /// They have answered, or changed it in Settings. (It is also said once the manager has a delegate.)
    nonisolated func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        Task { @MainActor in if !pages.isEmpty { look() } }
    }
    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations fixes: [CLLocation]) {
        Task { @MainActor in fixes.last.map(take) }
    }
    /// (there is none yet, or they have just said no: the one goes on until it is there or the time is up, the other comes as a change)
    nonisolated func locationManager(_: CLLocationManager, didFailWithError _: Error) {}
}
