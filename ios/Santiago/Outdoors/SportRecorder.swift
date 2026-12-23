import CoreLocation
import Foundation
import Observation

/// Measures how fast you ski or ride from your location while its switch is on, and keeps the sums in a file on this device only
/// (left out of backups).
@Observable
final class SportRecorder {
    let sport: Sport
    @ObservationIgnored private var _history: SportHistory?
    var history: SportHistory {
        access(keyPath: \.history)
        return loadHistory()
    }
    /// "Track my skiing speed", kept.
    var isOn: Bool {
        didSet {
            tracker = SportTracker(sport)
            defaults.set(isOn, forKey: key("track"))
        }
    }
    /// The pace ways are planned with, by name; "Mine": the one measured.
    private var paceName: String { didSet { defaults.set(paceName, forKey: key("pace")) } }

    @ObservationIgnored private var tracker: SportTracker
    @ObservationIgnored private var saving: Task<Void, Never>?
    private let defaults: UserDefaults
    private let file: URL
    /// What was measured is written at most this often (s).
    private static let saveS = 30.0

    init(_ sport: Sport, defaults: UserDefaults = .standard, folder: URL = OutdoorFiles.folder) {
        self.sport = sport
        self.defaults = defaults
        file = folder.appendingPathComponent("\(sport.rawValue)-history.json")
        tracker = SportTracker(sport)
        if PerfFlags.useOld { _ = loadHistory() }
        isOn = defaults.bool(forKey: "santiago.\(sport.rawValue).track")
        paceName = defaults.string(forKey: "santiago.\(sport.rawValue).pace") ?? ""
    }

    private func loadHistory() -> SportHistory {
        if let _history { return _history }
        let loaded = (try? Data(contentsOf: file)).map { SportHistory(sport, data: $0) } ?? SportHistory(sport)
        _history = loaded
        return loaded
    }

    private func key(_ name: String) -> String { "santiago.\(sport.rawValue).\(name)" }

    // MARK: Measuring

    /// The next fix, in this area; nil: in none.
    func record(_ fix: LiveFix, in area: SportArea?, simulated: Bool) {
        guard isOn, let area else { return reset() }
        guard let x = tracker.step(area, fix, simulated: simulated) else { return }
        var h = loadHistory()
        h.add(x, on: SwissTime.date(Date(timeIntervalSince1970: fix.time / 1000)))
        withMutation(keyPath: \.history) { _history = h }
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.saveS))
                if !Task.isCancelled { self?.save() }
            }
        }
    }

    func reset() { tracker = SportTracker(sport) }

    /// Writes what was measured since the last time (also as the app goes to the background).
    func save() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        if let data = _history?.data { OutdoorFiles.write(data, to: file, backedUp: false) }
    }

    /// "Delete my ski history": what was measured, and with it the pace "Mine".
    func delete() {
        saving?.cancel()
        saving = nil
        withMutation(keyPath: \.history) { _history = SportHistory(sport) }
        reset()
        if paceName == "Mine" { paceName = "" }
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: The pace

    /// Your own pace, once enough was measured.
    var mine: SportPace? { SportPace.measured(history) }
    var paces: [SportPace] { SportPace.presets(sport) + (mine.map { [$0] } ?? []) }

    var pace: SportPace {
        get { paces.first { $0.name == paceName } ?? .standard(sport) }
        set { paceName = newValue.name }
    }

    /// The table in the settings.
    var stats: SportStats? { SportStats(history) }
}

/// Where the add-ons keep what is yours.
nonisolated enum OutdoorFiles {
    static var folder: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("outdoors", isDirectory: true) }

    @discardableResult
    static func write(_ data: Data, to file: URL, backedUp: Bool = true) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            if !backedUp {
                var file = file, values = URLResourceValues()
                values.isExcludedFromBackup = true
                try file.setResourceValues(values)
            }
            return true
        } catch { return false }
    }
}
