import Foundation

/// The engine as the search asks it (a stand-in in the tests).
nonisolated protocol SearchEngine: Sendable {
    /// The app has a local session, including one still opening.
    var isAvailable: Bool { get }
    /// `quiet`: asked while typing, a failure says nothing about the engine.
    func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse
    func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
}

nonisolated final class LiveSearchEngine: SearchEngine {
    private let client: KanteClient

    init(_ client: KanteClient) {
        self.client = client
    }

    var isAvailable: Bool { client.local != nil }
    func wake() {
        client.wake()
    }

    func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
        try await client.search(r)
    }
    func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
        try await client.reverse(r)
    }
}

/// The answers of the last ten minutes: typing on, deleting a letter or searching again from nearly the same spot asks for
/// nothing twice, and two askers share one request. A failed one is forgotten.
nonisolated final class AnswerMemory: @unchecked Sendable {
    static let keepS = 600.0, most = 300
    private struct Entry { var id: Int; var at: Double; var answer: Task<any Sendable, any Error> }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var lastID = 0
    private let now: @Sendable () -> Double

    init(now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Whether the key has an answer, or one on its way.
    func has(_ key: String) -> Bool {
        lock.withLock { fresh(key) != nil }
    }

    private func fresh(_ key: String) -> Entry? {
        entries[key].flatMap { now() - $0.at < Self.keepS ? $0 : nil }
    }

    func kept<T: Sendable>(_ key: String, _ ask: @escaping @Sendable () async throws -> T) async throws -> T {
        let entry: Entry = lock.withLock {
            if let e = fresh(key) { return e }
            lastID += 1
            // (its own task: who asked first may be cancelled by the next letter, the answer is still wanted)
            let e = Entry(id: lastID, at: now(), answer: Task.detached { try await ask() })
            if entries[key] == nil, order.count >= Self.most { entries[order.removeFirst()] = nil }
            order.removeAll { $0 == key }
            order.append(key)
            entries[key] = e
            return e
        }
        do {
            guard let value = try await entry.answer.value as? T else { throw CocoaError(.coderInvalidValue) }
            return value
        } catch {
            lock.withLock {
                if entries[key]?.id == entry.id { entries[key] = nil; order.removeAll { $0 == key } }
            }
            throw error
        }
    }
}

nonisolated enum Within {
    /// How the search waits: its pauses and time limits. The tests stop it, so that no result depends on how fast the machine is.
    nonisolated(unsafe) static var sleep: @Sendable (_ seconds: Double) async throws
        -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// What `op` gives, or nil when it takes longer: it is left to finish then, nobody waits for it. Cancelled, `op` is as well, and
    /// nil is there at once; `op` does not begin where that was so before.
    /// (Not a task group: that ends only when all in it have, and an `op` that waits for another task's answer does not hear of its end.)
    static func seconds<T: Sendable>(_ s: Double, _ op: @escaping @Sendable () async -> T?) async -> T? {
        if Task.isCancelled { return nil }
        let once = Once<T?>(), sleep = Self.sleep
        let work = Task.detached { once.give(await op()) }
        let limit = Task.detached { try? await sleep(s); once.give(nil) }
        defer { limit.cancel() }
        return await withTaskCancellationHandler { await once.value } onCancel: {
            work.cancel()
            once.give(nil)
        }
    }

    /// The first value given, for the one who waits for it, before or after.
    private final class Once<V: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var given: V?, waiting: CheckedContinuation<V, Never>?
        var value: V {
            get async {
                await withCheckedContinuation { c in
                    let v = lock.withLock { () -> V? in if given == nil { waiting = c }; return given }
                    if let v { c.resume(returning: v) }
                }
            }
        }
        func give(_ v: V) {
            let c = lock.withLock { () -> CheckedContinuation<V, Never>? in
                guard given == nil else { return nil }
                given = v
                defer { waiting = nil }
                return waiting
            }
            c?.resume(returning: v)
        }
    }
}
