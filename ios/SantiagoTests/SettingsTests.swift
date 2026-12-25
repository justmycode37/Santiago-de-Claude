import XCTest
@testable import Santiago
// LOGIC_TEST

final class SettingsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testChangesAreSavedAndReloaded() {
        let d = defaults()
        let store = SettingsStore(defaults: d)
        store.settings.walkKmh = 5.5
        store.settings.wheelchair = true
        store.settings.modes = [.train, .bus]
        store.settings.language = "de"
        let again = SettingsStore(defaults: d)
        XCTAssertEqual(again.settings.walkKmh, 5.5)
        XCTAssertTrue(again.settings.wheelchair)
        XCTAssertEqual(again.settings.modes, [.train, .bus])
        XCTAssertEqual(again.settings.language, "de")
    }

    func testWhatCannotBeReadGivesTheDefaults() {
        let d = defaults()
        d.set(Data("{not json".utf8), forKey: SettingsStore.key)
        let store = SettingsStore(defaults: d), aside = Stored.damaged(SettingsStore.key)
        XCTAssertEqual(store.settings, Settings())
        // and is put aside before a change takes its place
        store.settings.wheelchair = true
        XCTAssertEqual(d.data(forKey: aside), Data("{not json".utf8))
        XCTAssertTrue(SettingsStore(defaults: d).settings.wheelchair)
    }

    func testWhatIsPutAsideStaysForAMonth() {
        let d = defaults(), broken = Data("{not json".utf8), aside = Stored.damaged(SettingsStore.key)
        d.set(broken, forKey: SettingsStore.key)
        SettingsStore(defaults: d).settings.wheelchair = true
        let saved = d.data(forKey: SettingsStore.key)
        func start(after days: Double) -> Settings {
            d.set(Date().timeIntervalSince1970 - days * 86_400, forKey: aside + ".since")
            return SettingsStore(defaults: d).settings
        }
        XCTAssertTrue(start(after: 29).wheelchair)
        XCTAssertEqual(d.data(forKey: aside), broken)
        XCTAssertTrue(start(after: 31).wheelchair)
        XCTAssertNil(d.object(forKey: aside))
        XCTAssertNil(d.object(forKey: aside + ".since"))
        XCTAssertEqual(d.data(forKey: SettingsStore.key), saved, "the settings are as they were")
    }

    func testOneValueThatCannotBeReadLeavesTheOthers() {
        let d = defaults()
        d.set(Data(#"{"wheelchair":true,"walkKmh":"fast","modes":["train","rocket"],"language":"de"}"#.utf8), forKey: SettingsStore.key)
        let s = SettingsStore(defaults: d).settings
        XCTAssertTrue(s.wheelchair)
        XCTAssertEqual(s.walkKmh, 4.7)
        XCTAssertEqual(s.modes, [.train])
        XCTAssertEqual(s.language, "de")
        XCTAssertNil(d.data(forKey: Stored.damaged(SettingsStore.key)))
    }

    func testUnknownAndMissingFieldsKeepTheirDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"walkKmh":4.9,"extraChangeMin":99,"somethingNew":1}"#.utf8))
        XCTAssertEqual(s.walkKmh, 4.7) // snaps to the nearest of the five speeds
        XCTAssertEqual(s.extraChangeMin, 0) // out of its range: the default
        XCTAssertTrue(s.flatterChanges)
        XCTAssertEqual(s.mapHidden, MapGroup.defaultHidden)
    }

    func testWhatWasSavedIsCleaned() throws {
        func read(_ json: String) throws -> Settings { try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        let s = try read(#"{"avoidHills":true,"ignoreHills":true,"maxWalkMin":61,"modes":["bus","rocket"],"mapHidden":["food","gone","toilets"],"liveVehicles":"yes"}"#)
        XCTAssertTrue(s.avoidHills && !s.ignoreHills)
        XCTAssertEqual(s.maxWalkMin, 20)
        XCTAssertEqual(s.modes, [.bus])
        XCTAssertEqual(Set(s.mapHidden), ["food", "toilets"])
        XCTAssertTrue(s.liveVehicles)
        XCTAssertNil(try read(#"{"modes":[]}"#).modes)
        XCTAssertNil(try read(#"{"modes":["train","tram","bus","ship","cableway"]}"#).modes)
        XCTAssertEqual(try read(#"{"mapHidden":[]}"#).mapHidden, [])
        XCTAssertEqual(try read(#"{"extraChangeMin":15,"maxWalkMin":5}"#).extraChangeMin, 15)
    }

    func testTheDefaultsAreTheWebsButForTheVehicles() {
        let s = Settings()
        XCTAssertTrue(s.liveVehicles)
        XCTAssertTrue(s.flatterChanges && s.map3d && s.twoFingerTurn && s.alightBuzz && s.tripNotice && s.haptics && s.searchHistory)
        XCTAssertFalse(s.stepFree || s.fewerStairs || s.noEscalators || s.wheelchair || s.autoSpeed || s.avoidHills || s.ignoreHills || s.lessOutside)
        XCTAssertFalse(s.firstPerson || s.newcomer || s.lowVision || s.freeFood || s.women || s.adaptiveSport || s.fareTracking || s.devOptions)
        XCTAssertTrue(s.walkKmh == 4.7 && s.extraChangeMin == 0 && s.maxWalkMin == 20 && s.modes == nil && s.language == nil)
    }

    /// Up to version 5 they were off at first, and every saved setting stored that: whoever comes from there has them on once. Off by choice stays off.
    func testTheVehiclesAreOnUntilSomebodyTurnsThemOff() {
        let d = defaults()
        d.set(Data(#"{"liveVehicles":false,"wheelchair":true}"#.utf8), forKey: SettingsStore.key)
        let store = SettingsStore(defaults: d)
        XCTAssertTrue(store.settings.liveVehicles && store.settings.wheelchair)
        store.settings.liveVehicles = false
        XCTAssertFalse(SettingsStore(defaults: d).settings.liveVehicles)
        store.settings.liveVehicles = true
        XCTAssertTrue(SettingsStore(defaults: d).settings.liveVehicles)
        // (only a yes says that it was chosen)
        for no in ["false", "null", "7"] {
            d.set(Data("{\"liveVehicles\":false,\"liveIsChosen\":\(no)}".utf8), forKey: SettingsStore.key)
            XCTAssertTrue(SettingsStore(defaults: d).settings.liveVehicles, no)
        }
        d.set(Data(#"{"liveVehicles":false,"liveIsChosen":true}"#.utf8), forKey: SettingsStore.key)
        XCTAssertFalse(SettingsStore(defaults: d).settings.liveVehicles)
    }

    func testFirstLayersAreEventsToiletsAndWater() {
        let hidden = Set(Settings().mapHidden)
        XCTAssertFalse(hidden.contains("events"))
        XCTAssertFalse(hidden.contains("toilets"))
        XCTAssertFalse(hidden.contains("water"))
        XCTAssertTrue(hidden.contains("food"))
        XCTAssertEqual(hidden.count, MapGroup.allCases.count - 3)
    }

    func testAStricterAccessNeedIncludesTheMilderOnes() {
        var s = Settings()
        s.wheelchair = true
        XCTAssertTrue(s.effective.stepFree)
        XCTAssertTrue(s.effective.fewerStairs)
        XCTAssertTrue(s.effective.noEscalators)
        XCTAssertEqual(s.planOptions.stairs, .never)
        XCTAssertFalse(s.planOptions.escalators)
        XCTAssertTrue(s.planOptions.wheelchair)
    }

    func testHillsChoiceDecidesFlatterChanges() {
        var s = Settings()
        s.ignoreHills = true
        XCTAssertFalse(s.effective.flatterChanges)
        s.ignoreHills = false
        s.avoidHills = true
        s.flatterChanges = false
        XCTAssertTrue(s.effective.flatterChanges)
    }

    func testEventTagsFollowTheInterests() {
        var s = Settings()
        XCTAssertEqual(s.eventTags, [])
        s.newcomer = true
        s.freeFood = true
        s.adaptiveSport = true
        XCTAssertEqual(s.eventTags, ["newcomers", "language", "free-food", "adaptive-sport"])
    }

    func testNearestSpeedPreset() {
        XCTAssertEqual(Settings.nearestPreset(4.5).kmh, 4.7)
        XCTAssertEqual(Settings.nearestPreset(10).kmh, 6.5)
        XCTAssertEqual(Settings.nearestPreset(0.5).kmh, 3)
    }
}

final class AddonsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testANewDeviceGetsNoAddOns() {
        let a = Addons(defaults: defaults(), existingDevice: false)
        XCTAssertEqual(a.installed, [])
        XCTAssertEqual(a.available.count, Addon.allCases.count)
        XCTAssertFalse(a.isEnabled(.ar))
    }

    func testANewDeviceKeepsNoAddOnsAfterTheIntroduction() {
        let d = defaults()
        _ = Addons(defaults: d, existingDevice: false)
        XCTAssertNil(d.object(forKey: Addons.key), "that nothing was found is not written")
        Addons.keepNone(d) // (the introduction is done)
        // the next start, once the introduction is done, must not take it for a device used before the add-ons
        XCTAssertEqual(Addons(defaults: d, existingDevice: true).installed, [])
    }

    func testADeviceUsedBeforeKeepsEveryFeature() {
        let d = defaults()
        let a = Addons(defaults: d, existingDevice: true)
        XCTAssertTrue(Addon.allCases.allSatisfy(a.isEnabled))
        XCTAssertEqual(a.enabledCount, Addon.allCases.count { $0.problem == nil })
        XCTAssertNil(d.object(forKey: Addons.key))
        a.remove(.events)
        Addons.keepNone(d) // (a choice stays)
        let again = Addons(defaults: d, existingDevice: false) // saved: the flag is not asked again
        XCTAssertTrue(again.isEnabled(.fares))
        XCTAssertFalse(again.isInstalled(.events))
    }

    func testAChoiceThatCannotBeReadIsPutAside() {
        let d = defaults(), bad = Data("nonsense".utf8)
        d.set(bad, forKey: Addons.key)
        let a = Addons(defaults: d, existingDevice: true)
        XCTAssertEqual(d.data(forKey: Addons.key), bad)
        a.remove(.events)
        XCTAssertEqual(d.data(forKey: Stored.damaged(Addons.key)), bad)
        XCTAssertFalse(Addons(defaults: d).isInstalled(.events))
    }

    func testAChoicePutAsideStaysForAMonth() {
        let d = defaults(), bad = Data("nonsense".utf8), aside = Stored.damaged(Addons.key)
        d.set(bad, forKey: Addons.key)
        let a = Addons(defaults: d, existingDevice: true)
        a.remove(.events)
        let saved = d.data(forKey: Addons.key)
        func start(after days: Double) -> [String: Bool] {
            d.set(Date().timeIntervalSince1970 - days * 86_400, forKey: aside + ".since")
            return Addons(defaults: d, existingDevice: false).on
        }
        XCTAssertEqual(start(after: 29), a.on)
        XCTAssertEqual(d.data(forKey: aside), bad)
        XCTAssertEqual(start(after: 31), a.on)
        XCTAssertNil(d.object(forKey: aside))
        XCTAssertNil(d.object(forKey: aside + ".since"))
        XCTAssertEqual(d.data(forKey: Addons.key), saved, "the choice is as it was")
    }

    func testGetSwitchRemove() {
        let d = defaults()
        let a = Addons(defaults: d, existingDevice: false)
        a.install(.events)
        XCTAssertTrue(a.isInstalled(.events) && a.isEnabled(.events))
        a.setEnabled(.events, false)
        XCTAssertTrue(a.isInstalled(.events))
        XCTAssertFalse(a.isEnabled(.events))
        a.setEnabled(.ar, true) // not installed: nothing
        XCTAssertFalse(a.isInstalled(.ar))
        XCTAssertEqual(Addons(defaults: d).installed, [.events])
        a.remove(.events)
        XCTAssertEqual(Addons(defaults: d).installed, [])
    }

    func testTheSavedShapeIsTheWebApps() {
        let data = Data(#"{"v":1,"on":{"places":true,"ar":false,"from-the-future":true}}"#.utf8)
        let on = Addons.parse(data)
        XCTAssertEqual(on, ["places": true, "ar": false])
        XCTAssertNil(Addons.parse(Data("nonsense".utf8)))
    }

    /// Ticked in the map's layers sheet or in Settings: the same list, in the groups' order.
    func testAGroupOfPlacesIsShownAndHidden() {
        var s = Settings()
        XCTAssertTrue(s.shows(.toilets) && !s.shows(.food))
        s.show(.food, true)
        s.show(.toilets, false)
        s.show(.toilets, false)
        XCTAssertTrue(s.shows(.food) && !s.shows(.toilets) && s.shows(.events))
        XCTAssertEqual(s.mapHidden, MapGroup.allCases.map(\.rawValue).filter { !["events", "water", "food"].contains($0) })
        s.show(.food, false)
        s.show(.toilets, true)
        XCTAssertEqual(s, Settings())
    }
}
