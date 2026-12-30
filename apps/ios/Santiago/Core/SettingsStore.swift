import Foundation
import Observation

/// A transport type the traveller can switch off in Settings.
enum TransportMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case train, tram, bus, ship, cableway
    var id: String { rawValue }
    var label: String {
        switch self {
        case .train: return "Train"
        case .tram: return "Tram"
        case .bus: return "Bus"
        case .ship: return "Boat"
        case .cableway: return "Cable car and funicular"
        }
    }
}

/// The settings, saved on the device (apps/web/src/settings-store.ts in the web app).
struct Settings: Codable, Equatable, Sendable {
    var stepFree = StartupPolicy.Defaults.stepFree
    var fewerStairs = StartupPolicy.Defaults.fewerStairs
    var noEscalators = StartupPolicy.Defaults.noEscalators
    var wheelchair = StartupPolicy.Defaults.wheelchair
    /// Walking speed, one of the five presets: 3, 4, 4.7 (what the timetable assumes), 5.5, 6.5 km/h.
    var walkKmh = StartupPolicy.Defaults.walkKmh
    var autoSpeed = StartupPolicy.Defaults.autoSpeed
    var avoidHills = StartupPolicy.Defaults.avoidHills
    var ignoreHills = StartupPolicy.Defaults.ignoreHills
    var flatterChanges = StartupPolicy.Defaults.flatterChanges
    /// Minutes added to every change.
    var extraChangeMin = StartupPolicy.Defaults.extraChangeMin
    /// The longest single walk, in minutes.
    var maxWalkMin = StartupPolicy.Defaults.maxWalkMin
    /// "Less outside": of the journeys, the one with the least time in the cold that is little later.
    var lessOutside = StartupPolicy.Defaults.lessOutside
    var lessWalking = StartupPolicy.Defaults.lessWalking
    var fewerChanges = StartupPolicy.Defaults.fewerChanges
    /// The transport types to travel with; nil = all.
    var modes: [TransportMode]? = nil
    /// Events and places: the map groups switched off (all but events, toilets and drinking water at first).
    var mapHidden: [String] = MapGroup.defaultHidden
    /// The vehicles on the map, where it is near enough. The first-use value comes from Rust.
    var liveVehicles = StartupPolicy.Defaults.liveVehicles
    /// The map lies tilted where it is near enough, with mountains and buildings.
    var map3d = StartupPolicy.Defaults.map3d
    /// Two fingers turn the map (else they only zoom and tilt it).
    var twoFingerTurn = StartupPolicy.Defaults.twoFingerTurn
    var firstPerson = StartupPolicy.Defaults.firstPerson
    /// While a trip is followed: the phone buzzes once when your stop is next.
    var alightBuzz = StartupPolicy.Defaults.alightBuzz
    /// While a trip is followed: its next step on the lock screen, and an alert when a platform changes or a ride is cancelled.
    var tripNotice = StartupPolicy.Defaults.tripNotice
    /// What is touched answers in the hand (`Haptics`). The warning to get off has its own switch, `alightBuzz`.
    var haptics = StartupPolicy.Defaults.haptics
    var newcomer = StartupPolicy.Defaults.newcomer
    var lowVision = StartupPolicy.Defaults.lowVision
    var freeFood = StartupPolicy.Defaults.freeFood
    var women = StartupPolicy.Defaults.women
    var adaptiveSport = StartupPolicy.Defaults.adaptiveSport
    var fareTracking = StartupPolicy.Defaults.fareTracking
    var searchHistory = StartupPolicy.Defaults.searchHistory
    /// Developer mode: always off in the App Store's build, whatever is stored.
    var devOptions = StartupPolicy.Defaults.devOptions
    /// The interface language (a Google Translate code); nil = the device's.
    var language: String? = nil
    /// "system", "light" or "dark".
    var appearance = StartupPolicy.Defaults.appearance

    // A stored JSON record can contain partial switches or a damaged field.
    // Preserve the distinction between a missing key and an unreadable value for Rust.
    enum Field: Codable {
        case flag(Bool), number(Double), text(String), list([Field]), invalid

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Bool.self) { self = .flag(v) }
            else if let v = try? c.decode(Double.self) { self = .number(v) }
            else if let v = try? c.decode(String.self) { self = .text(v) }
            else if let v = try? c.decode([Field].self) { self = .list(v) }
            else { self = .invalid }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .flag(let v): try c.encode(v)
            case .number(let v): try c.encode(v)
            case .text(let v): try c.encode(v)
            case .list(let v): try c.encode(v)
            case .invalid: try c.encodeNil()
            }
        }
    }

    private struct Request<Record: Encodable>: Encodable {
        let saved: Record
        let reset: String?
        let layers = MapGroup.allCases.map(\.rawValue)
    }

    private struct Resolution: Decodable {
        struct Effective: Decodable {
            let stepFree, fewerStairs, noEscalators, flatterChanges: Bool
        }
        struct Options: Decodable {
            let walkSpeed: Float, stairs: Int, escalators: Bool, wheelchair: Bool, hills: Int
            let flatterChanges: Bool, transferMarginS: Int32, maxWalkMin: Float, modes: [Int]?
        }
        let saved: Settings, effective: Effective, options: Options, eventTags: [String], paceIndex: Int
    }

    private static func resolve(_ saved: some Encodable, reset: String? = nil) -> Resolution {
        guard let answer: Resolution = Rules.ask(.preferences, Request(saved: saved, reset: reset))
        else { preconditionFailure("Settings require the local Rust client") }
        return answer
    }

    static func read(_ record: [String: Field]?) -> Settings {
        var settings = resolve(record).saved
        #if !DEBUG
            settings.devOptions = false
        #endif
        return settings
    }

    fileprivate func resetting() -> Settings {
        Self.resolve(self, reset: "all").saved
    }

    static let extraChangeRange = 0 ... StartupPolicy.maxExtra,
               maxWalkRange = StartupPolicy.minWalk ... StartupPolicy.maxWalk, maxWalkStep = 5

    /// The transport types as they are kept: nil for all of them, and for none, as there is no journey without one.
    static func types(_ on: some Sequence<TransportMode>) -> [TransportMode]? {
        resolve(["modes": Array(on)]).saved.modes
    }

    struct SpeedPreset: Hashable, Sendable { let label: String; let kmh: Double }
    static let speedPresets: [SpeedPreset] = zip(["Slow", "Relaxed", "Normal", "Brisk", "Fast"], StartupPolicy.paces)
        .map { SpeedPreset(label: $0.0, kmh: $0.1) }
    static func nearestPreset(_ kmh: Double) -> SpeedPreset {
        speedPresets[resolve(["walkKmh": kmh]).paceIndex]
    }

    /// Apply the constraints only to the copy used by a journey.
    var effective: Settings {
        let p = Self.resolve(self)
        var result = p.saved
        result.stepFree = p.effective.stepFree
        result.fewerStairs = p.effective.fewerStairs
        result.noEscalators = p.effective.noEscalators
        result.flatterChanges = p.effective.flatterChanges
        return result
    }

    var eventTags: [String] { Self.resolve(self).eventTags }

    var planOptions: Kante_V1_PlanOptions {
        let p = Self.resolve(self).options
        return .with {
            $0.walkSpeed = p.walkSpeed
            $0.stairs = Kante_V1_Stairs(rawValue: p.stairs)!
            $0.escalators = p.escalators
            $0.wheelchair = p.wheelchair
            $0.hills = Kante_V1_Hills(rawValue: p.hills)!
            $0.flatterChanges = p.flatterChanges
            $0.transferMarginS = p.transferMarginS
            $0.maxWalkMin = p.maxWalkMin
            $0.modes = (p.modes ?? []).map { Kante_V1_Mode(rawValue: $0)! }
        }
    }

    /// What the engine chooses journeys by, wherever a trip has no preferences of its own.
    var routePreferences: Kante_V1_Choose {
        .with {
            $0.lessWalking = lessWalking
            $0.flatter = avoidHills
            $0.fewerChanges = fewerChanges
            $0.lessOutside = lessOutside
        }
    }
}

/// The settings as the app observes them; every change is saved.
@Observable
final class SettingsStore {
    static let key = "santiago.settings.v1"
    var settings: Settings { didSet { save() } }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let stored = defaults.object(forKey: Self.key) else {
            settings = Settings()
            return
        }
        let record = (stored as? Data).flatMap { try? JSONDecoder().decode([String: Settings.Field].self, from: $0) }
        settings = Settings.read(record)
        if record == nil { defaults.set(stored, forKey: Stored.damaged(Self.key)) }
    }

    func reset() {
        settings = settings.resetting()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
    }
}
