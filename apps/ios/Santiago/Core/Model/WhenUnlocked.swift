import Foundation
import Observation

/// Several storages that are opened together: the app's own and the app group's. One that is not itself again keeps all of them shut.
nonisolated struct AllUnlocked: KeptLock {
    let locks: [any KeptLock]
    init(_ locks: [any KeptLock]) {
        self.locks = locks
    }

    var state: KeptState {
        let states = locks.map(\.state)
        return states.contains(.locked) ? .locked : states.contains(.empty) ? .empty : .open
    }
    var isReal: Bool { locks.allSatisfy(\.isReal) }
    func leave() {
        for l in locks { l.leave() }
    }
}

/// Makes what reads the device's storage: at once as a rule, and where iOS started the app before the first unlock after a restart, as soon
/// as it is unlocked. Until then there is none of it, so nothing can be read as empty and written back.
@Observable
final class WhenUnlocked<Value> {
    private(set) var value: Value?
    /// It is unlocked, but the defaults stay empty in this process: only a new start helps. (Nothing is made then: it would be written over what is there.)
    private(set) var isStuck = false

    @ObservationIgnored private let lock: any KeptLock
    @ObservationIgnored private let isUnlocked: () -> Bool?
    @ObservationIgnored private let make: () -> Value
    @ObservationIgnored private let every: Duration
    @ObservationIgnored private var wasLocked = false
    /// The iPhone was unlocked already as this process began: its defaults are the real ones. Known from the second look on.
    @ObservationIgnored private var beganUnlocked: Bool?
    @ObservationIgnored private let began = ContinuousClock.now
    @ObservationIgnored private let atOnce: Duration
    @ObservationIgnored private var looksAtEmpty = 0
    @ObservationIgnored private var refusals = 0
    /// So many looks are waited (3 s) for defaults that are empty, or a file that is refused, though it is unlocked.
    private static var patience: Int { 15 }

    /// - Parameters:
    ///   - atOnce: a second look later than this says nothing of how it was at the beginning: the process may have slept meanwhile
    ///   - isUnlocked: whether the iPhone is unlocked now; nil: it is, but the app is not in front. Not asked before the app runs.
    init(
        _ lock: any KeptLock,
        every: Duration = .milliseconds(200),
        atOnce: Duration = .seconds(1),
        isUnlocked: @escaping () -> Bool? = { nil },
        make: @escaping () -> Value
    ) {
        (self.lock, self.every, self.atOnce, self.isUnlocked, self.make) = (lock, every, atOnce, isUnlocked, make)
        look(isFirst: true)
        guard value == nil else { return }
        // (looked at again and again, and at once as the app runs: iOS says "unlocked" only to an app that is running at that moment)
        Task { [weak self] in
            while self?.isMissing() == true { try? await Task.sleep(for: every) }
        }
    }
    // (written out: Swift 6.3.3 crashes when it optimises the one it makes by itself)
    nonisolated deinit {}
    private func isMissing() -> Bool {
        look()
        return value == nil
    }

    func look() {
        look(isFirst: false)
    }
    private func look(isFirst: Bool) {
        guard value == nil else { return }
        switch lock.state {
        case .open: open()
        case .locked:
            wasLocked = true
            if !isFirst { refused(isUnlocked()) }
        case .empty:
            looksAtEmpty += 1
            guard looksAtEmpty >= Self.patience else { return }
            // (started unlocked, and still nothing: the defaults are really gone)
            if wasLocked { if !isStuck { isStuck = true } } else { open() }
        }
    }

    /// A file that stays refused on an iPhone in use is not locked, something else is wrong with it: the app must not wait for ever.
    private func refused(_ isUnlocked: Bool?) {
        if beganUnlocked == nil { beganUnlocked = isUnlocked != false && ContinuousClock.now - began < atOnce }
        if isUnlocked == false { refusals = 0 }
        guard isUnlocked == true else { return }
        refusals += 1
        guard refusals >= Self.patience else { return }
        // (a process from before the unlock may still have the empty defaults: those are not written back)
        if lock.isReal || beganUnlocked == true { open() } else if !isStuck { isStuck = true }
    }

    private func open() {
        value = make()
        isStuck = false
        lock.leave()
    }

    /// As soon as it is there.
    func ready() async -> Value {
        while true {
            if let value { return value }
            try? await Task.sleep(for: every)
        }
    }
}
