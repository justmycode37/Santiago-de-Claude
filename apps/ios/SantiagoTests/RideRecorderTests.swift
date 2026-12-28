import CoreLocation
import Foundation
import Testing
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
