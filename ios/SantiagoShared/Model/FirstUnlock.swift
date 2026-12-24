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
                    preferences: .libraryDirectory.appending(path: "Preferences/\(Bundle.main.bundleIdentifier ?? "").plist"), defaults: .standard)
    }
    /// The app group's.
    static func group(_ name: String, in folder: URL, defaults: UserDefaults) -> FirstUnlock {
        FirstUnlock(mark: folder.appending(path: "unlocked"), preferences: folder.appending(path: "Library/Preferences/\(name).plist"), defaults: defaults)
    }

    var state: KeptState {
        let found = attempt(mark)
        if Self.isRefused(found) { return .locked }
        // (never opened by a version that leaves the mark: the first start ever has no defaults either)
        guard found == 0 else { return Self.isRefused(attempt(preferences)) ? .locked : .open }
        if defaults.bool(forKey: Self.sign) { return .open }
        defaults.synchronize() // (only here, where it is unlocked: they are read again)
        return defaults.bool(forKey: Self.sign) ? .open : .empty
    }

    func leave() {
        if !defaults.bool(forKey: Self.sign) { defaults.set(true, forKey: Self.sign) }
        guard !FileManager.default.fileExists(atPath: mark.path) else { return }
        try? FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data([1]).write(to: mark, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func isRefused(_ e: Int32) -> Bool { e == EPERM || e == EACCES }
    private static func attempt(_ file: URL) -> Int32 {
        let f = Darwin.open(file.path, O_RDONLY | O_CLOEXEC)
        guard f >= 0 else { return errno }
        close(f)
        return 0
    }
}
