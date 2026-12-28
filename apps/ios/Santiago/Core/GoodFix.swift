import CoreLocation

extension LocationService {
    /// Where the traveller is, when that is known well enough to say what leaves from there and when to go: a fix of the last two minutes
    /// that is less than 500 m off (as the AR camera asks for its stops, AR/Model/ScanSession.swift). nil: say that it is looked for, and
    /// plan nothing from an older one. None without "Precise Location", not even the last exact one from before. A page that uses it calls `keepFixGood` while it is on show.
    var goodFix: CLLocation? {
        location
            .flatMap {
                isCurrent && (isPrecise || isSimulated) && (0 ..< StartPosition.roughM)
                    .contains($0.horizontalAccuracy) ? $0 : nil
            }
    }

    /// Until the task ends `goodFix` does not run out, also while the phone lies still (`StillHere`). `who`: the page, as in `want`.
    func keepFixGood(for who: String) async {
        var still = StillHere(), renewed = -Double.infinity
        defer { want([], for: who) }
        while !Task.isCancelled {
            lookAtFix()
            var isAsking = false
            // (without "Precise Location" no fix is ever good: the page asks for that instead)
            if isAuthorized, isPrecise, case .ask(let anew) = still.step(
                location.map { .init($0) },
                now: Date().timeIntervalSince1970
            ) {
                isAsking = true
                want([.way], for: who)
                if anew { renew() }
            } else {
                want([], for: who)
                // (a rough place comes a few times an hour only, and a train goes far meanwhile)
                let now = ProcessInfo.processInfo.systemUptime
                if isAuthorized, !isPrecise,
                   StillHere.isRoughOld(age: fixAge, asked: now - renewed) { renewed = now; renew() }
            }
            try? await Task.sleep(for: .seconds(isAsking ? 1 : 15))
        }
    }

    /// Waits so many seconds; where there is no `goodFix`, only until one comes.
    func rest(_ seconds: Double) async {
        lookAtFix()
        guard !hasGoodFix else { try? await Task.sleep(for: .seconds(seconds)); return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            group
                .addTask { @MainActor in for await isGood in Observations({ self.hasGoodFix }) where isGood { return } }
            await group.next()
            group.cancelAll()
        }
    }
}

private nonisolated extension StillHere.Fix {
    init(_ l: CLLocation) {
        self.init(accuracy: l.horizontalAccuracy, at: l.timestamp.timeIntervalSince1970)
    }
}
