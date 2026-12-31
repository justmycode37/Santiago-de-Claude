import Foundation

/// Loads what of the map is wanted before anybody looks at it: round where they are, and along the journey they follow. What that is, when it is worth it,
/// when it is tried again and what is given up is decided in Rust (`Ahead` and `Step` in engine/rust/crates/rules/src/map_files.rs). Here it waits, loads and
/// cancels as it is told.
final class MapAhead {
    private let files: MapFiles, isDear: @Sendable () -> Bool, wait: @Sendable (_ seconds: Double) async -> Void
    /// Rust's own, from one question to the next.
    private var ahead: MapFilesWire.Ahead?
    private var wanted: [MapFiles.Shelf: [MapFilesWire.Wanted]] = [:]
    private var work: [MapFiles.Shelf: Task<Void, Never>] = [:]

    /// - Parameter isDear: data is saved, or there is no network
    init(files: MapFiles, isDear: @escaping @Sendable () -> Bool,
         wait: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) })
    {
        (self.files, self.isDear, self.wait) = (files, isDear, wait)
    }

    func place(_ at: MapFilesWire.Point, speed: Double?, now: Double = ProcessInfo.processInfo.systemUptime) {
        take(MapFilesWire.place(.init(ahead: ahead, at: at, now: now, speed: speed)))
    }

    /// The ways of the journey they follow, when they are others; none: they follow none.
    func journey(rides: [[MapFilesWire.Point]] = [], stops: [MapFilesWire.Point] = [],
                 walks: [[MapFilesWire.Point]] = [])
    {
        take(MapFilesWire.journey(.init(ahead: ahead, rides: rides, stops: stops, walks: walks)))
    }

    /// There is a network that may be used.
    func online() {
        take(MapFilesWire.online(.init(ahead: ahead)))
    }

    /// The app may not know where they are any more: what tells of it goes, and what is still on its way does not come.
    func forgetPlace() {
        take(MapFilesWire.forget(.init(ahead: ahead)))
        files.forget()
    }

    private func take(_ step: MapFilesWire.Step?) {
        guard let step else { return }
        ahead = step.ahead
        for shelf in step.cancel { work.removeValue(forKey: shelf)?.cancel() }
        for start in step.start {
            let shelf = start.shelf
            if let files = start.files { wanted[shelf] = files }
            guard let wanted = wanted[shelf] else { continue }
            work[shelf]?.cancel()
            let isDear = isDear
            work[shelf] = Task { [weak self, files, wait] in
                await wait(start.afterS)
                guard !Task.isCancelled else { return }
                let outcome = await files.keep(wanted, on: shelf, isDear: isDear)
                guard !Task.isCancelled, let self else { return }
                take(MapFilesWire.ended(.init(ahead: ahead, outcome: outcome, shelf: shelf, turn: start.turn)))
            }
        }
    }
}
