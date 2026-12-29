import CoreLocation
import Foundation
import Testing
import UIKit
@testable import Santiago

/// The files of recorded rides (`RideRecorder`): they stay on the phone, and go.
@MainActor struct RideRecorderTests {
    private let folder = URL.temporaryDirectory.appending(
        path: "rides-\(UUID().uuidString)",
        directoryHint: .isDirectory
    )
    private var fix: LiveFix { .init(coordinate: .init(latitude: 47, longitude: 8), accuracy: 5, time: 1000) }

    @Test func itIsOffUntilItIsTurnedOn() {
        let r = RideRecorder(folder: folder)
        r.note(.fix(fix), at: 1)
        #expect(!r.isOn && !FileManager.default.fileExists(atPath: folder.path))
    }

    /// In TestFlight's app it records while the app is used; turned off by hand it stays off, also in the next start.
    @Test func inTestFlightItBeginsByItselfUntilItIsTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "rides-\(UUID().uuidString)")),
            center = NotificationCenter()
        let comesIntoSight = { center.post(name: UIApplication.willEnterForegroundNotification, object: nil) }
        let r = RideRecorder(folder: folder, defaults: defaults)
        r.appStarts(center)
        for origin in [RideKeeping.Origin.debug, .unknown, .appStore] {
            r.begins(in: origin, isInFront: true)
            comesIntoSight()
            #expect(!r.isOn && !r.isWanted)
        }
        // (started out of sight, it waits)
        r.begins(in: .testFlight, isInFront: false)
        #expect(!r.isOn && r.isWanted)
        comesIntoSight()
        #expect(r.isOn)
        // one that ended by itself is followed by the next
        r.stop()
        #expect(r.isWanted)
        comesIntoSight()
        #expect(r.isOn)
        r.turn(false)
        comesIntoSight()
        #expect(!r.isOn && !r.isWanted)
        let next = RideRecorder(folder: folder, defaults: defaults)
        next.begins(in: .testFlight, isInFront: true)
        #expect(!next.isOn && !next.isWanted)
        next.turn(true)
        #expect(next.isOn && next.isWanted)
        next.deleteAll()
    }

    @Test func aRecordingIsInNoBackupAndCanBeDeleted() throws {
        let r = RideRecorder(folder: folder)
        var began = 0
        r.begins = { began += 1 }
        r.start()
        r.start()
        r.note(.fix(fix), at: 1)
        #expect(r.isOn && began == 1 && r.files.count == 1)
        r.stop()
        let file = try #require(r.files.first)
        #expect(!r.isOn && file.bytes > 0)
        #expect(RideLog.read(try Data(contentsOf: file.url)).count == 2)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // (a report of a crash is made of another folder, and of nothing else)
        #expect(!CrashShelf.own.folder.path.contains("Rides"))
        r.deleteAll()
        #expect(r.files.isEmpty && !FileManager.default.fileExists(atPath: folder.path))
    }

    /// The lines wait for each other, and are in the file as soon as the app may be ended: out of sight, at its end, and when there are many.
    @Test func theLinesAreWrittenTogetherAndInTime() async throws {
        let r = RideRecorder(folder: folder), center = NotificationCenter()
        r.appStarts(center)
        r.start()
        let url = try #require(r.files.first).url
        func lines() throws -> Int {
            RideLog.read(try Data(contentsOf: url)).count
        }
        for k in 1 ... 5 { r.note(.fix(fix), at: Double(k)) }
        #expect(try lines() == 0, "they wait")
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(try lines() == 6, "with its first line")
        // (in the background it goes on)
        r.note(.fix(fix), at: 6)
        center.post(name: UIApplication.willTerminateNotification, object: nil)
        #expect(try lines() == 7)
        for k in 0 ..< 1000 { r.note(.fix(fix), at: Double(10 + k)) }
        r.stop()
        #expect(try lines() == 1007, "each once, also those written on the way")
        r.deleteAll()
    }

    /// A phone that lies still tells nothing more: what was told is written all the same.
    @Test(.timeLimit(.minutes(1))) func whatWaitsIsWrittenByItself() async throws {
        let file = try #require(RideFile(in: folder, at: .now)), began = ContinuousClock.now
        file.write(.walks, at: 1)
        let url = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first)
        while try Data(contentsOf: url).isEmpty, began.duration(to: .now) < .seconds(30) {
            try await Task.sleep(for: .milliseconds(200))
        }
        let took = began.duration(to: .now)
        let lines = try RideLog.read(Data(contentsOf: url))
        #expect(file.bytes > 0 && lines.count == 1)
        #expect(took > .seconds(RideFile.waitsS - 1) && took < .seconds(15), "\(took)")
        file.close()
        try FileManager.default.removeItem(at: folder)
    }

    @Test func itEndsTenMinutesAfterTheRide() {
        let r = RideRecorder(folder: folder), now = Date().timeIntervalSince1970
        r.start()
        r.note(.init(), at: 1, hasPlan: false)
        r.endIfOver(now + 3600)
        #expect(r.isOn)
        r.note(.init(id: "a"), at: 2, hasPlan: false)
        r.note(.init(), at: 3, hasPlan: false)
        r.endIfOver(now + 500)
        #expect(r.isOn)
        r.endIfOver(now + 700)
        #expect(!r.isOn)
        r.deleteAll()
    }

    /// An app that sleeps for days does not start anew: it looks when it comes into sight, and a ride that is recorded then knows of it.
    @Test func anOldOneGoesWhenTheAppComesIntoSight() async throws {
        let r = RideRecorder(folder: folder), center = NotificationCenter()
        var comes: [Bool] = []
        r.comes = { comes.append($0) }
        r.appStarts(center)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appending(path: "ride-\(Int(Date().timeIntervalSince1970 - 8 * 86400)).jsonl")
        try Data("{}".utf8).write(to: old)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(FileManager.default.fileExists(atPath: old.path) && comes.isEmpty)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(!FileManager.default.fileExists(atPath: old.path) && comes.isEmpty)
        r.start()
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(comes == [false, true])
        r.deleteAll()
    }

    /// Rough fixes say that they go fast, and better ones are asked for; when the app is to forget where they are, no more.
    @Test func whatIsForgottenAsksForNoBetterFixes() throws {
        let defaults = try #require(UserDefaults(suiteName: "own-\(UUID().uuidString)"))
        let own = OwnVehicle(map: MapModel(defaults: defaults), clock: EngineClock(), layout: VehicleLayout())
        var goes = false
        own.goes = { goes = $0 }
        for k in 0 ... 12 {
            own.take(CLLocation(
                coordinate: LiveGeo.offset(fix.coordinate, east: 250 * Double(k), north: 0),
                altitude: 500,
                horizontalAccuracy: 80,
                verticalAccuracy: 80,
                timestamp: AppClock.now.addingTimeInterval(10 * Double(k - 12))
            ))
        }
        #expect(goes)
        own.reset()
        #expect(!goes)
    }

    /// Who has the App Store's app now has none of what they recorded as a tester; where nobody can tell which app it is it stays until it is too old.
    @Test func theyGoInTheAppStoresApp() {
        let r = RideRecorder(folder: folder)
        for (origin, stays) in [(RideKeeping.Origin.testFlight, true), (.debug, true), (.unknown, true),
                                (.appStore, false)]
        {
            r.start()
            r.stop()
            r.goes(with: origin)
            #expect(r.files.isEmpty != stays)
        }
    }

    @Test func anOldOneGoesWhenTheAppStarts() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Int(Date().timeIntervalSince1970 - 8 * 86400), new = Int(Date().timeIntervalSince1970 - 86400)
        for t in [old, new] { try Data("{}".utf8).write(to: folder.appending(path: "ride-\(t).jsonl")) }
        let r = RideRecorder(folder: folder)
        r.clean()
        #expect(r.files.map(\.url.lastPathComponent) == ["ride-\(new).jsonl"])
        r.deleteAll()
    }
}
