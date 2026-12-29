import CoreLocation
import Observation

/// Where the watch is, asked for only while a page needs it, and no longer than until it is known well enough (`NearFix`): on a watch it costs most of all.
@Observable final class Position: NSObject {
    enum State: Equatable {
        /// Nobody has asked yet.
        case unknown
        case asking
        /// It was looked for long enough. While a page needs it, it is looked for again now and then, and this stays until there is one.
        case missing
        /// They have said no, or somebody has for them (Screen Time).
        case refused
        /// "Precise Location" is off: what there is is kilometres wide, no place to leave from.
        case imprecise
        case at(CLLocationCoordinate2D, metres: Double)

        static func == (a: State, b: State) -> Bool {
            switch (a, b) {
            case (.unknown, .unknown), (.asking, .asking), (.missing, .missing), (.refused, .refused),
                 (.imprecise, .imprecise): true
            case (.at(let p, let m), .at(let q, let n)): p.latitude == q.latitude && p.longitude == q
                .longitude && m == n
            default: false
            }
        }
    }
    private(set) var state = State.unknown
    /// They are nowhere to be found any more; `isRefused`: it may not be known.
    @ObservationIgnored var lost: ((_ isRefused: Bool) -> Void)?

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
    /// than a minute: a page that is looked at for long.
    /// - Parameter page: who says so, as one page comes before the other has gone. (Two in one file need a name each.)
    func want(_ isWanted: Bool, for page: String = #fileID) {
        if isWanted { pages.insert(page); look() } else if pages.remove(page) != nil, pages.isEmpty {
            rest()
            if state == .asking || state == .missing { say(.unknown) }
        }
    }
    /// "Try again", for the pages that need it.
    func retry() {
        guard !pages.isEmpty else { return }
        if state == .missing { say(.asking) }
        look()
    }
    /// The app is back after a while, or a page is opened after one that did not need it: where they were then says nothing. A page that needs it looks again.
    func forgetOld() {
        guard let known, !NearFix.isHeld(known, now: Date()) else { return }
        self.known = nil
        if case .at = state { say(.unknown) }
        if !pages.isEmpty { look() }
    }

    private func look() {
        switch manager.authorizationStatus {
        case .notDetermined:
            say(.asking)
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            guard manager.accuracyAuthorization == .fullAccuracy else { return stop(.imprecise) }
            let now = Date()
            if let last = manager.location, NearFix.takes(last, over: known, now: now) { known = last }
            if let known, NearFix.isHeld(known, now: now) { say(known) } else {
                known = nil
                if state != .missing { say(.asking) }
            }
            guard NearFix.isDue(known, now: now), looking == nil else { return }
            manager.startUpdatingLocation()
            looking = Task { [weak self] in
                try? await Task.sleep(for: .seconds(NearFix.looksS))
                if !Task.isCancelled { self?.giveUp() }
            }
        default: stop(.refused)
        }
    }

    /// They have changed what may be known. While no page needs it nothing is looked for, but what may not be known goes at once.
    private func allowed() {
        guard pages.isEmpty else { return look() }
        switch manager.authorizationStatus {
        case .denied, .restricted: stop(.refused)
        case .authorizedWhenInUse, .authorizedAlways:
            if manager.accuracyAuthorization != .fullAccuracy { stop(.imprecise) }
            else if state == .refused || state == .imprecise { say(.unknown) }
        default: break
        }
    }

    private func take(_ l: CLLocation) {
        let now = Date()
        guard looking != nil, NearFix.takes(l, over: known, now: now) else { return }
        known = l
        say(l)
        if !NearFix.isDue(l, now: now) { rest() }
    }

    /// Looks no longer; what is known by now stays.
    private func rest() {
        looking?.cancel()
        looking = nil
        manager.stopUpdatingLocation()
    }
    /// The time is up. What was known before stays while it is good.
    private func giveUp() {
        rest()
        if let known, NearFix.isGood(known, now: Date()) { return }
        known = nil
        guard state != .missing else { return }
        say(.missing)
        lost?(false)
    }
    private func stop(_ why: State) {
        rest()
        known = nil
        guard state != why else { return }
        say(why)
        lost?(true)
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
        Task { @MainActor in allowed() }
    }
    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations fixes: [CLLocation]) {
        Task { @MainActor in fixes.last.map(take) }
    }
    /// (there is none yet, or they have just said no: the one goes on until it is there or the time is up, the other comes as a change)
    nonisolated func locationManager(_: CLLocationManager, didFailWithError _: Error) {}
}
