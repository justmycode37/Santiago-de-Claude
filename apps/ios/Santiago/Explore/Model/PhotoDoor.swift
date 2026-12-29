import Foundation

/// Before Wikimedia is asked for a photo one waits here: two are loaded at a time, none twice, and nothing for a while when it says it is too much.
/// Those nobody waits for any more (scrolled by) are never asked for.
actor PhotoDoor {
    nonisolated static let most = 2

    private struct Waiting { var id: Int, name: String, go: CheckedContinuation<Bool, Never> }
    private var inside: Set<String> = [], waiting: [Waiting] = [], last = 0
    private var closedUntil = ContinuousClock.now

    /// `load`, as soon as it is this one's turn; nil at once while the door is closed, and for whoever has gone.
    func pass<T: Sendable>(_ name: String, _ load: @Sendable () async -> T?) async -> T? {
        guard await enter(name) else { return nil }
        defer { leave(name) }
        guard !Task.isCancelled, !isClosed else { return nil }
        return await load()
    }

    var isClosed: Bool { .now < closedUntil }

    /// It was too much: nobody asks for so long.
    func close(for time: Duration) {
        closedUntil = max(closedUntil, .now + time)
    }

    /// How long, by what the answer says ("Retry-After" in seconds): a minute where it says nothing, ten at most.
    nonisolated static func pause(_ said: String?) -> Duration {
        .seconds(min(
            600,
            max(10, said.flatMap { Int($0) } ?? 60)
        ))
    }

    private func enter(_ name: String) async -> Bool {
        if inside.count < Self.most, !inside.contains(name) { inside.insert(name); return true }
        last += 1
        let id = last
        return await withTaskCancellationHandler {
            await withCheckedContinuation { go in
                if Task.isCancelled { go.resume(returning: false) } else { waiting.append(Waiting(
                    id: id,
                    name: name,
                    go: go
                )) }
            }
        } onCancel: { Task { await self.giveUp(id) } }
    }

    private func leave(_ name: String) {
        inside.remove(name)
        while inside.count < Self.most, let i = waiting.firstIndex(where: { !inside.contains($0.name) }) {
            let next = waiting.remove(at: i)
            inside.insert(next.name)
            next.go.resume(returning: true)
        }
    }

    private func giveUp(_ id: Int) {
        if let i = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: i).go.resume(returning: false) }
    }
}
