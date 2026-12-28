import Foundation

/// The engine as the search asks it (a stand-in in the tests).
nonisolated protocol SearchEngine: Sendable {
    /// False when it is switched off, and for half a minute after it did not answer.
    var isAvailable: Bool { get }
    /// What it said of itself; nil until it has.
    var knownMeta: Kante_V1_Meta? { get }
    @discardableResult func ready() async -> Kante_V1_Meta?
    /// `quiet`: asked while typing, a failure says nothing about the engine.
    func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse
    func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
}

nonisolated extension SearchEngine {
    func has(_ feature: String) -> Bool {
        knownMeta?.features.contains(feature) == true
    }

    /// `has`, waiting up to a second and a half for the engine to say what it can do.
    func can(_ feature: String) async -> Bool {
        guard isAvailable else { return false }
        if knownMeta == nil { _ = await Within.seconds(1.5) { await self.ready() } }
        return has(feature)
    }

    /// The engine knows the official register of addresses and the names of the national map: swisstopo is not asked.
    var knowsNames: Bool { isAvailable && has("search-register") && has("search-names") }
    /// The engine's places come with their pictures: Wikidata is not asked.
    var hasPictures: Bool { has("search-pictures") }
}

/// The app's engine client for the search, with the web client's rest after a failure (apps/web/src/engine.ts `available`).
nonisolated final class LiveSearchEngine: SearchEngine, @unchecked Sendable {
    static let restS = 30.0
    private let client: KanteClient
    private let lock = NSLock()
    private var downAt: Double?

    init(_ client: KanteClient) {
        self.client = client
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    /// (the engine in the app goes on while the server rests)
    var isAvailable: Bool {
        client
            .baseURL != nil &&
            (client.sides?.local.isReady == true || lock
                .withLock { downAt.map { Self.now - $0 >= Self.restS } ?? true })
    }
    var knownMeta: Kante_V1_Meta? { client.knownMeta }
    func ready() async -> Kante_V1_Meta? {
        await client.ready()
    }
    /// The device is online again: the engine is asked again at once.
    func wake() {
        lock.withLock { downAt = nil }
        client.wake()
    }

    func search(_ r: Kante_V1_SearchRequest,
                quiet: Bool) async throws
        -> Kante_V1_SearchResponse
    {
        try await call(quiet) { try await self.client.search(r) }
    }
    func reverse(_ r: Kante_V1_ReverseRequest) async throws
        -> Kante_V1_Place
    {
        try await call(false) { try await self.client.reverse(r) }
    }

    private func call<T>(_ quiet: Bool, _ ask: () async throws -> T) async throws -> T {
        do {
            let answer = try await ask()
            lock.withLock { downAt = nil }
            return answer
        } catch {
            switch (error as? KanteError)?.reason {
            case .refused: lock.withLock { downAt = nil }
            case .down where !quiet: lock.withLock { downAt = Self.now }
            default: break
            }
            throw error
        }
    }
}

/// The public services the search falls back on (swisstopo, Photon, OpenStreetMap, Wikidata), as one function.
nonisolated struct SearchWeb: Sendable {
    /// The body of an answer with a status of 200 … 299.
    var get: @Sendable (_ url: URL, _ timeout: TimeInterval) async throws -> Data

    /// Bytes of an answer. (Most have some 50 kB; what Wikidata knows of 40 cities is far more.)
    static let maxBytes = 64 << 20

    static let live = SearchWeb { url, timeout in
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let (data, response) = try await SearchHTTP.session.data(for: request, upTo: maxBytes)
        try SearchHTTP.check(response)
        return data
    }
}

/// The search's shared HTTP: one session, a generic client name, the device's language.
nonisolated enum SearchHTTP {
    static let session: URLSession = {
        // Nothing asked (what you typed, near where) is kept on disk, and no cookie tells these services it is you again.
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 8
        c.httpAdditionalHeaders = ["User-Agent": "Santiago-iOS"]
        return URLSession(configuration: c)
    }()

    struct Failure: Error { var status: Int }

    static func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse,
           !(200 ..< 300).contains(http.statusCode) { throw Failure(status: http.statusCode) }
    }

    /// The device's language when it is one of `supported`, else English.
    static func language(of supported: [String]) -> String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return supported.contains(code) ? code : "en"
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
