import Foundation

/// The work of a store by name, one of each at a time.
final class OneByOne {
    private var running: [String: (id: Int, task: Task<Void, Never>)] = [:]
    private var count = 0

    func isRunning(_ name: String) -> Bool {
        running[name] != nil
    }

    /// Runs `work`; while one of this name is under way it is left out or, with `isLater`, takes its place: the traveller's last word counts.
    func run(_ name: String, isLater: Bool = false, _ work: @escaping () async -> Void) {
        if isLater { cancel(name) }
        guard running[name] == nil else { return }
        count += 1
        let id = count
        running[name] = (id, Task { [weak self] in
            await work()
            if let self, running[name]?.id == id { running[name] = nil }
        })
    }

    func cancel(_ name: String) {
        running.removeValue(forKey: name)?.task.cancel()
    }
    func cancelAll() {
        for t in running.values { t.task.cancel() }
        running = [:]
    }
}
