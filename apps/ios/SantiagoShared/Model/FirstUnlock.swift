import Foundation

/// Whether what the app keeps can be read. After a restart of the iPhone it cannot before the first unlock, and iOS may start the app or a
/// widget before that. `UserDefaults` then says "nothing there", and who believes it writes over what is there (docs/architecture.md).
nonisolated enum KeptState: Sendable {
    case open
    /// Not unlocked since the restart: nothing may be read or written.
    case locked
    /// Unlocked, but `UserDefaults` does not have what is certainly in it.
    case empty
}

nonisolated protocol KeptLock: Sendable {
    var state: KeptState { get }
    /// What must be in the defaults is there: they are the real ones. Asked only where it is certain that the iPhone is unlocked.
    var isReal: Bool { get }
    /// What is kept was read: from now on it is known what to expect there.
    func leave()
}

/// A small file that iOS opens only after the first unlock, and a value in the defaults that must be there when the file is.
/// (`isProtectedDataAvailable` says no whenever the iPhone is locked, also later, and extensions do not have it.)
nonisolated struct FirstUnlock: KeptLock, @unchecked Sendable {
    let mark: URL
    /// Where iOS keeps the defaults. It has the same protection: it answers where there is no mark yet, after an update, say.
    let preferences: URL
    let defaults: UserDefaults
    /// Tries to open a file; 0, or the system's error.
    var attempt: @Sendable (URL) -> Int32 = Self.attempt

    static let sign = "santiago.kept"

    /// The app's own, or an extension's.
    static var own: FirstUnlock {
        FirstUnlock(mark: .applicationSupportDirectory.appending(path: "unlocked"),
                    preferences: .libraryDirectory
                        .appending(path: "Preferences/\(Bundle.main.bundleIdentifier ?? "").plist"),
                    defaults: .standard)
    }
    /// The app group's.
    static func group(_ name: String, in folder: URL, defaults: UserDefaults) -> FirstUnlock {
        FirstUnlock(
            mark: folder.appending(path: "unlocked"),
            preferences: folder.appending(path: "Library/Preferences/\(name).plist"),
            defaults: defaults
        )
    }

    var state: KeptState {
        let found = attempt(mark)
        if Self.isRefused(found) { return .locked }
        // (never opened by a version that leaves the mark: the first start ever has no defaults either)
        guard found == 0 else {
            let file = attempt(preferences)
            return Self.isRefused(file) ? .locked : file == 0 && isWithoutItsFile ? .empty : .open
        }
        return isReal ? .open : .empty
    }

    /// Without a mark there is no sign either: the defaults are empty ones where they have nothing of what is in their file.
    private var isWithoutItsFile: Bool {
        // (the system's own keys are answered from elsewhere too)
        let keys = (NSDictionary(contentsOf: preferences)?.allKeys as? [String] ?? [])
            .filter { !$0.hasPrefix("Apple") && !$0.hasPrefix("NS") }
        func hasNone() -> Bool {
            keys.allSatisfy { defaults.object(forKey: $0) == nil }
        }
        guard !keys.isEmpty, hasNone() else { return false }
        defaults.synchronize()
        return hasNone()
    }

    var isReal: Bool {
        if defaults.bool(forKey: Self.sign) { return true }
        defaults.synchronize() // (only where it is unlocked: they are read again)
        return defaults.bool(forKey: Self.sign)
    }

    func leave() {
        if !defaults.bool(forKey: Self.sign) { defaults.set(true, forKey: Self.sign) }
        guard attempt(mark) != 0 else { return } // (one that is refused though it is unlocked is made anew)
        try? FileManager.default.createDirectory(
            at: mark.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? Data([1]).write(to: mark, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func isRefused(_ e: Int32) -> Bool {
        e == EPERM || e == EACCES
    }
    private static func attempt(_ file: URL) -> Int32 {
        let f = Darwin.open(file.path, O_RDONLY | O_CLOEXEC)
        guard f >= 0 else { return errno }
        close(f)
        return 0
    }
}
