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
    /// The engine's modes this choice stands for.
    var kanteModes: [Kante_V1_Mode] {
        switch self {
        case .train: return [.rail, .rack]
        case .tram: return [.tram, .metro]
        case .bus: return [.bus, .onDemand, .other]
        case .ship: return [.boat]
        case .cableway: return [.cableway, .funicular, .lift]
        }
    }
}

/// The settings, saved on the device (apps/web/src/settings-store.ts in the web app).
struct Settings: Codable, Equatable, Sendable {
    var stepFree = false
    var fewerStairs = false
    var noEscalators = false
    var wheelchair = false
    /// Walking speed, one of the five presets: 3, 4, 4.7 (what the timetable assumes), 5.5, 6.5 km/h.
    var walkKmh = 4.7
    var autoSpeed = false
    var avoidHills = false
    var ignoreHills = false
    var flatterChanges = true
    /// Minutes added to every change.
    var extraChangeMin = 0
    /// The longest single walk, in minutes.
    var maxWalkMin = 20
    /// "Less outside": of the journeys, the one with the least time in the cold that is little later.
    var lessOutside = false
    var lessWalking = false
    var fewerChanges = false
    /// The transport types to travel with; nil = all.
    var modes: [TransportMode]? = nil
    /// Events and places: the map groups switched off (all but events, toilets and drinking water at first).
    var mapHidden: [String] = MapGroup.defaultHidden
    /// The vehicles on the map, where it is near enough. On at first (the web has them off).
    var liveVehicles = true
    /// Stored since they are on at first. Settings without it are from before, when "off" was stored though nobody had chosen it.
    private(set) var liveIsChosen = true
    /// The map lies tilted where it is near enough, with mountains and buildings.
    var map3d = true
    /// Two fingers turn the map (else they only zoom and tilt it).
    var twoFingerTurn = true
    var firstPerson = false
    /// While a trip is followed: the phone buzzes once when your stop is next.
    var alightBuzz = true
    /// While a trip is followed: its next step on the lock screen, and an alert when a platform changes or a ride is cancelled.
    var tripNotice = true
    /// What is touched answers in the hand (`Haptics`). The warning to get off has its own switch, `alightBuzz`.
    var haptics = true
    var newcomer = false
    var lowVision = false
    var freeFood = false
    var women = false
    var adaptiveSport = false
    var fareTracking = false
    var searchHistory = true
    /// Developer mode: always off in the App Store's build, whatever is stored.
    var devOptions = false
    /// The interface language (a Google Translate code); nil = the device's.
    var language: String? = nil
    /// "system", "light" or "dark".
    var appearance = "system"

    init() {}

    // Decode tolerantly: a field this build does not know or one missing keeps its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings.init()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: k)) ?? def
        }
        stepFree = v(.stepFree, d.stepFree); fewerStairs = v(.fewerStairs, d.fewerStairs)
        noEscalators = v(.noEscalators, d.noEscalators); wheelchair = v(.wheelchair, d.wheelchair)
        walkKmh = Settings.nearestPreset(v(.walkKmh, d.walkKmh)).kmh; autoSpeed = v(.autoSpeed, d.autoSpeed)
        avoidHills = v(.avoidHills, d.avoidHills); ignoreHills = v(.ignoreHills, d.ignoreHills)
        flatterChanges = v(.flatterChanges, d.flatterChanges)
        if avoidHills { ignoreHills = false }
        // (a number out of its range is not one that was picked here)
        let extra = v(.extraChangeMin, d.extraChangeMin), walk = v(.maxWalkMin, d.maxWalkMin)
        extraChangeMin = Settings.extraChangeRange.contains(extra) ? extra : d.extraChangeMin
        maxWalkMin = Settings.maxWalkRange.contains(walk) ? walk : d.maxWalkMin
        lessOutside = v(.lessOutside, d.lessOutside)
        lessWalking = v(.lessWalking, d.lessWalking)
        fewerChanges = v(.fewerChanges, d.fewerChanges)
        // (a type or a layer this build does not know is left out, not the whole list)
        modes = Settings.types(v(.modes, [String]()).compactMap(TransportMode.init(rawValue:)))
        if let hidden = try? c.decodeIfPresent([String].self, forKey: .mapHidden) {
            mapHidden = MapGroup.allCases.map(\.rawValue).filter(hidden.contains)
        }
        liveVehicles = v(.liveIsChosen, false) ? v(.liveVehicles, d.liveVehicles) : d.liveVehicles
        map3d = v(.map3d, d.map3d); twoFingerTurn = v(.twoFingerTurn, d.twoFingerTurn)
        alightBuzz = v(.alightBuzz, d.alightBuzz); tripNotice = v(.tripNotice, d.tripNotice)
        haptics = v(.haptics, d.haptics)
        firstPerson = v(.firstPerson, d.firstPerson); newcomer = v(.newcomer, d.newcomer); lowVision = v(
            .lowVision,
            d.lowVision
        )
        freeFood = v(.freeFood, d.freeFood); women = v(.women, d.women); adaptiveSport = v(
            .adaptiveSport,
            d.adaptiveSport
        )
        fareTracking = v(.fareTracking, d.fareTracking); searchHistory = v(.searchHistory, d.searchHistory)
        #if DEBUG
            devOptions = v(.devOptions, d.devOptions)
        #endif
        language = v(.language, d.language); appearance = v(.appearance, d.appearance)
    }

    static let extraChangeRange = 0 ... 15, maxWalkRange = 5 ... 60, maxWalkStep = 5

    /// The transport types as they are kept: nil for all of them, and for none, as there is no journey without one.
    static func types(_ on: some Sequence<TransportMode>) -> [TransportMode]? {
        let on = Set(on), all = TransportMode.allCases
        return on.isEmpty || on.count == all.count ? nil : all.filter(on.contains)
    }

    struct SpeedPreset: Hashable, Sendable { let label: String; let kmh: Double }
    static let speedPresets: [SpeedPreset] = [
        .init(label: "Slow", kmh: 3), .init(label: "Relaxed", kmh: 4), .init(label: "Normal", kmh: 4.7),
        .init(label: "Brisk", kmh: 5.5), .init(label: "Fast", kmh: 6.5),
    ]
    static func nearestPreset(_ kmh: Double) -> SpeedPreset {
        speedPresets.min { abs($0.kmh - kmh) < abs($1.kmh - kmh) }!
    }

    /// The settings as journeys use them (`effective()` in apps/web/src/settings.ts): a wheelchair means step-free, step-free
    /// means fewer stairs and no escalators, avoiding hills walks the flatter way at changes and ignoring them never does.
    var effective: Settings {
        var e = self
        e.stepFree = stepFree || wheelchair
        e.fewerStairs = fewerStairs || e.stepFree
        e.noEscalators = noEscalators || e.stepFree
        e.flatterChanges = avoidHills || (flatterChanges && !ignoreHills)
        return e
    }

    /// The event tags switched on under "Events for you"; none = every event.
    var eventTags: [String] {
        var tags: [String] = []
        if newcomer { tags += ["newcomers", "language"] }
        if lowVision { tags += ["blind-low-vision"] }
        if freeFood { tags += ["free-food"] }
        if women { tags += ["women"] }
        if adaptiveSport { tags += ["adaptive-sport"] }
        return tags
    }

    /// The engine's plan options for these settings.
    var planOptions: Kante_V1_PlanOptions {
        let s = effective
        var o = Kante_V1_PlanOptions()
        o.walkSpeed = Float((s.walkKmh / 3.6 * 1000).rounded() / 1000)
        o.stairs = s.stepFree ? .never : s.fewerStairs ? .avoid : .ok
        o.escalators = !s.noEscalators
        o.wheelchair = s.wheelchair
        o.hills = s.avoidHills ? .avoid : s.ignoreHills ? .ignore : .normal
        o.flatterChanges = s.flatterChanges
        // (who walks slower than most, or without steps, gets a minute more at each change)
        o.transferMarginS = Int32(max(s.extraChangeMin * 60, s.stepFree || s.wheelchair || s.walkKmh < 4.7 ? 60 : 0))
        o.maxWalkMin = Float(s.maxWalkMin)
        if let modes = s.modes, !modes.isEmpty { o.modes = modes.flatMap(\.kanteModes) }
        return o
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
        let data = defaults.data(forKey: Self.key), read = data.flatMap { try? JSONDecoder().decode(
            Settings.self,
            from: $0
        ) }
        settings = read ?? Settings()
        // (one value that cannot be read is left out by itself; here none could be: the next change must not write over them)
        if let data, read == nil { defaults.set(data, forKey: Stored.damaged(Self.key)) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
    }
}
