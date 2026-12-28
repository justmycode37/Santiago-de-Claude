import Foundation
import Testing
@testable import Santiago

/// What iOS answers for the files `FirstUnlock` goes by, in the app's own container. (The simulator locks no files: "refused" can only be played.)
@MainActor struct FirstUnlockFilesTests {
    /// The first start ever: no mark, and no preferences yet. "Not there" is no "refused", or the app would wait.
    @Test func theFirstStartEverIsOpen() throws {
        let own = FirstUnlock.own, name = "never-\(UUID().uuidString)"
        let mark = own.mark.deletingLastPathComponent().appending(path: name),
            preferences = own.preferences.deletingLastPathComponent().appending(path: name + ".plist")
        #expect(own.attempt(mark) == ENOENT)
        #expect(own.attempt(preferences) == ENOENT)
        // (nor is a folder that is not there yet)
        #expect(own.attempt(own.preferences.deletingLastPathComponent().appending(path: "\(name)/x.plist")) == ENOENT)
        #expect(FirstUnlock(mark: mark, preferences: preferences, defaults: try #require(UserDefaults(suiteName: name)))
            .state == .open)
    }

    /// The defaults really are in the file that is tried where there is no mark.
    @Test func theDefaultsAreInTheFileThatIsTried() async {
        let own = FirstUnlock.own, key = "first-unlock-files-test"
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.synchronize()
        // (written by a process of the system, a moment later)
        for _ in 0 ..< 100 where own.attempt(own.preferences) != 0 { try? await Task.sleep(for: .milliseconds(100)) }
        #expect(own.attempt(own.preferences) == 0, "\(own.preferences.path)")
    }

    /// The app these tests run in has started: its mark is there, with the sign.
    @Test func theAppHasLeftItsMark() {
        #expect(FirstUnlock.own.attempt(FirstUnlock.own.mark) == 0 && FirstUnlock.own.state == .open)
    }
}
