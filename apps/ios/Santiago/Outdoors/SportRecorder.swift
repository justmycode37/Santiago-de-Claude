import CoreLocation
import Foundation
import Observation

/// Measures how fast you ski or ride from your location while its switch is on, and keeps the sums in a file on this device only
/// (left out of backups).
@Observable
final class SportRecorder {
    let sport: Sport
    private(set) var history: SportHistory
    /// "Track my skiing speed", kept.
    var isOn: Bool {
        didSet {
            tracker = SportTracker(sport)
            if !isOn { save() }
            defaults.set(isOn, forKey: key("track"))
            stoppedOn = nil
        }
    }
    /// The day it was stopped by hand ("2026-12-24"): on that day nothing is measured.
    var stoppedOn: String? { didSet { defaults.set(stoppedOn, forKey: key("stopped")) } }
    /// The pace ways are planned with, by name; "Mine": the one measured.
    private var paceName: String { didSet { defaults.set(paceName, forKey: key("pace")) } }

    @ObservationIgnored private var tracker: SportTracker
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// There is a file, but it could not be read: it is put aside before a new one takes its place.
    @ObservationIgnored private var isUnread = false
    private let defaults: UserDefaults
    private let file: URL
    /// What was measured is written at most this often (s).
    private static let saveS = 30.0

    init(_ sport: Sport, defaults: UserDefaults = .standard, folder: URL = OutdoorFiles.folder) {
        self.sport = sport
        self.defaults = defaults
        file = folder.appendingPathComponent("\(sport.rawValue)-history.json")
        tracker = SportTracker(sport)
        let data = try? Data(contentsOf: file)
        history = data.map { SportHistory(sport, data: $0) } ?? SportHistory(sport)
        isUnread = data.map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] == nil } ?? FileManager
            .default.fileExists(atPath: file.path)
        isOn = defaults.bool(forKey: "santiago.\(sport.rawValue).track")
        stoppedOn = defaults.string(forKey: "santiago.\(sport.rawValue).stopped")
        paceName = defaults.string(forKey: "santiago.\(sport.rawValue).pace") ?? ""
    }

    private func key(_ name: String) -> String {
        "santiago.\(sport.rawValue).\(name)"
    }

    // MARK: Measuring

    /// The next fix, in this area; nil: in none. Whether a stretch was measured with it.
    /// `sight`: what of the area is there, where that is known already.
    @discardableResult
    func record(_ fix: LiveFix, in area: SportArea?, sight: SportSight? = nil, simulated: Bool) -> Bool {
        guard isOn, let area else { reset(); return false }
        guard let x = tracker.step(area, fix, sight: sight, simulated: simulated) else { return false }
        history.add(x, on: SwissTime.date(Date(timeIntervalSince1970: fix.time / 1000)))
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.saveS))
                if !Task.isCancelled { self?.save() }
            }
        }
        return true
    }

    func reset() {
        tracker = SportTracker(sport)
    }

    /// Writes what was measured since the last time (also as the app is left, and as the switch goes off).
    func save() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        if isUnread {
            guard (try? FileManager.default.moveItem(
                at: file,
                to: file.deletingLastPathComponent()
                    .appendingPathComponent("\(asideName)\(UUID().uuidString.prefix(8)).json")
            )) != nil else { return }
            isUnread = false
        }
        if let data = history.data { OutdoorFiles.write(data, to: file, backedUp: false) }
    }
    private var asideName: String { "\(sport.rawValue)-history-damaged-" }

    /// "Delete my ski history": what was measured, and with it the pace "Mine".
    func delete() {
        saving?.cancel()
        saving = nil
        history = SportHistory(sport)
        reset()
        if paceName == "Mine" { paceName = "" }
        isUnread = false
        let folder = file.deletingLastPathComponent(), aside = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        )) ?? []
        for old in [file] + aside
            .filter({ $0.lastPathComponent.hasPrefix(asideName) }) { try? FileManager.default.removeItem(at: old) }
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
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "outdoors",
            isDirectory: true
        )
    }

    @discardableResult
    static func write(_ data: Data, to file: URL, backedUp: Bool = true) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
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
