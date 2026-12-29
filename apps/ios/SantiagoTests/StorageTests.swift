// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

nonisolated final class StorageTests: XCTestCase {
    private let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
    private let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)

    func testSettingsRoundTripAndDefaults() {
        let store = InMemoryKeyValueStore()
        let storage = AppStorage(store: store)
        XCTAssertEqual(storage.loadSettings(), UserSettings())

        let updated = UserSettings(
            theme: .dark,
            language: .de,
            walkSpeed: .fast,
            stepFree: true,
            avoidStairs: true,
            showLiveVehicles: false
        )
        storage.saveSettings(updated)
        XCTAssertEqual(storage.loadSettings(), updated)
    }

    func testSavedPlacesToggleAndDeduplication() {
        let storage = AppStorage(store: InMemoryKeyValueStore())
        XCTAssertTrue(storage.loadSavedPlaces().isEmpty)

        storage.toggleSavedPlace(bern)
        storage.toggleSavedPlace(zurich)
        XCTAssertEqual(storage.loadSavedPlaces().map(\.id), [zurich.id, bern.id])

        storage.toggleSavedPlace(bern)
        XCTAssertEqual(storage.loadSavedPlaces().map(\.id), [zurich.id])
    }

    func testRecentPlacesOrdersMostRecentFirstAndCapsAtLimit() {
        let storage = AppStorage(store: InMemoryKeyValueStore())
        for idx in 0 ..< 25 {
            let place = AppPlace(
                id: "st:\(8500000 + idx)",
                kind: .station,
                name: "Stop \(idx)",
                point: GeoPoint(lat: 46.9 + Double(idx) * 0.001, lon: 7.4)
            )
            storage.recordRecentPlace(place)
        }
        let recent = storage.loadRecentPlaces()
        XCTAssertEqual(recent.count, AppStorage.maxRecentPlaces)
        XCTAssertEqual(recent.first?.id, "st:8500024")

        // Re-selecting an existing entry promotes it without duplicating.
        let promoted = recent.last!
        let afterPromote = storage.recordRecentPlace(promoted)
        XCTAssertEqual(afterPromote.count, AppStorage.maxRecentPlaces)
        XCTAssertEqual(afterPromote.first?.id, promoted.id)

        storage.clearRecentPlaces()
        XCTAssertTrue(storage.loadRecentPlaces().isEmpty)
    }

    func testSavedJourneysAddDeduplicateAndRemove() {
        let storage = AppStorage(store: InMemoryKeyValueStore())
        var proto = Kante_V1_Journey()
        proto.id = "j1"
        proto.dep = 1_767_000_000
        proto.arr = 1_767_003_600
        proto.durationS = 3600
        let summary = JourneySummary(proto: proto, from: bern, to: zurich)

        let saved = SavedJourney(journey: summary, from: bern, to: zurich, savedAt: Date(timeIntervalSince1970: 100))
        storage.addSavedJourney(saved)
        storage.addSavedJourney(saved)
        XCTAssertEqual(storage.loadSavedJourneys().count, 1)

        storage.removeSavedJourney(id: saved.id)
        XCTAssertTrue(storage.loadSavedJourneys().isEmpty)
    }

    func testCorruptDataFallsBackSafelyToDefaults() {
        let backing = InMemoryKeyValueStore()
        let garbage = Data("{{not valid json".utf8)
        backing.set(garbage, forKey: AppStorage.Keys.settings)
        backing.set(garbage, forKey: AppStorage.Keys.savedPlaces)
        backing.set(garbage, forKey: AppStorage.Keys.savedJourneys)
        backing.set(garbage, forKey: AppStorage.Keys.recentPlaces)

        let storage = AppStorage(store: backing)
        XCTAssertEqual(storage.loadSettings(), UserSettings())
        XCTAssertTrue(storage.loadSavedPlaces().isEmpty)
        XCTAssertTrue(storage.loadSavedJourneys().isEmpty)
        XCTAssertTrue(storage.loadRecentPlaces().isEmpty)
    }
}
