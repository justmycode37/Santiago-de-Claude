import Foundation

/// Minimal key-value store abstraction so persistence tests need no disk or shared `UserDefaults`.
nonisolated protocol KeyValueStore: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

/// Production `UserDefaults` backing store.
nonisolated final class UserDefaultsStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    func set(_ data: Data?, forKey key: String) {
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Thread-safe in-memory store for isolated unit tests.
nonisolated final class InMemoryKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    func set(_ data: Data?, forKey key: String) {
        lock.withLock {
            if let data {
                values[key] = data
            } else {
                values.removeValue(forKey: key)
            }
        }
    }
}

/// Corrupt-data-resilient persistence for saved places, saved journeys, search history, and user settings.
nonisolated final class AppStorage: @unchecked Sendable {
    enum Keys {
        static let savedPlaces = "santiago.v2.savedPlaces"
        static let savedJourneys = "santiago.v2.savedJourneys"
        static let recentPlaces = "santiago.v2.recentPlaces"
        static let settings = "santiago.v2.settings"
    }

    static let maxRecentPlaces = 20
    static let maxSavedJourneys = 50

    private let store: KeyValueStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: KeyValueStore = UserDefaultsStore()) {
        self.store = store
    }

    // MARK: - Settings

    func loadSettings() -> UserSettings {
        decode(UserSettings.self, forKey: Keys.settings) ?? UserSettings()
    }

    func saveSettings(_ settings: UserSettings) {
        encode(settings, forKey: Keys.settings)
    }

    // MARK: - Saved Places

    func loadSavedPlaces() -> [AppPlace] {
        decode([AppPlace].self, forKey: Keys.savedPlaces) ?? []
    }

    func saveSavedPlaces(_ places: [AppPlace]) {
        encode(places, forKey: Keys.savedPlaces)
    }

    @discardableResult
    func toggleSavedPlace(_ place: AppPlace) -> [AppPlace] {
        var list = loadSavedPlaces()
        if let index = list.firstIndex(where: { $0.id == place.id }) {
            list.remove(at: index)
        } else {
            list.insert(place, at: 0)
        }
        saveSavedPlaces(list)
        return list
    }

    // MARK: - Saved Journeys

    func loadSavedJourneys() -> [SavedJourney] {
        decode([SavedJourney].self, forKey: Keys.savedJourneys) ?? []
    }

    func saveSavedJourneys(_ journeys: [SavedJourney]) {
        encode(Array(journeys.prefix(Self.maxSavedJourneys)), forKey: Keys.savedJourneys)
    }

    @discardableResult
    func addSavedJourney(_ journey: SavedJourney) -> [SavedJourney] {
        var list = loadSavedJourneys().filter { $0.id != journey.id }
        list.insert(journey, at: 0)
        let capped = Array(list.prefix(Self.maxSavedJourneys))
        saveSavedJourneys(capped)
        return capped
    }

    @discardableResult
    func removeSavedJourney(id: String) -> [SavedJourney] {
        let list = loadSavedJourneys().filter { $0.id != id }
        saveSavedJourneys(list)
        return list
    }

    // MARK: - Recent Places

    func loadRecentPlaces() -> [AppPlace] {
        decode([AppPlace].self, forKey: Keys.recentPlaces) ?? []
    }

    @discardableResult
    func recordRecentPlace(_ place: AppPlace) -> [AppPlace] {
        var list = loadRecentPlaces().filter { $0.id != place.id }
        list.insert(place, at: 0)
        let capped = Array(list.prefix(Self.maxRecentPlaces))
        encode(capped, forKey: Keys.recentPlaces)
        return capped
    }

    func clearRecentPlaces() {
        store.set(nil, forKey: Keys.recentPlaces)
    }

    // MARK: - Helpers

    private func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = store.data(forKey: key) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? encoder.encode(value) {
            store.set(data, forKey: key)
        }
    }
}
