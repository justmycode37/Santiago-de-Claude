import Foundation
import Observation

/// Makes what reads the device's storage: at once as a rule, and where iOS started the app before the first unlock after a restart, as soon
/// as it is unlocked. Until then there is none of it, so nothing can be read as empty and written back.
@Observable
final class WhenUnlocked<Value> {
    private(set) var value: Value?
    /// It is unlocked, but the defaults stay empty in this process: only a new start helps. (Nothing is made then: it would be written over what is there.)
    private(set) var isStuck = false

    @ObservationIgnored private let lock: any KeptLock
    @ObservationIgnored private let make: () -> Value
    @ObservationIgnored private let every: Duration
    @ObservationIgnored private var wasLocked = false
    @ObservationIgnored private var looksAtEmpty = 0
    /// So many looks are defaults waited for that are empty though it is unlocked.
    private static var patience: Int { 15 }

    init(_ lock: any KeptLock, every: Duration = .milliseconds(200), make: @escaping () -> Value) {
        (self.lock, self.every, self.make) = (lock, every, make)
        look()
        guard value == nil else { return }
        // (looked at again and again: iOS says "unlocked" only to an app that is running at that moment)
        Task { [weak self] in
            while self?.value == nil {
                try? await Task.sleep(for: every)
                guard let self else { return }
                look()
            }
        }
    }

    func look() {
        guard value == nil else { return }
        switch lock.state {
        case .open: open()
        case .locked: wasLocked = true
        case .empty:
            looksAtEmpty += 1
            guard looksAtEmpty >= Self.patience else { return }
            // (started unlocked, and still nothing: the defaults are really gone)
            if wasLocked { if !isStuck { isStuck = true } } else { open() }
        }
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
