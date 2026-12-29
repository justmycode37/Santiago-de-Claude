import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import SwiftProtobuf

/// Low-level HTTP transport abstraction for testing `KanteClient` without network I/O.
nonisolated protocol KanteTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Default ephemeral `URLSession` transport (no cookies, no disk cache).
nonisolated final class URLSessionKanteTransport: KanteTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 45
            #if !os(Linux)
                config.waitsForConnectivity = false
            #endif
            self.session = URLSession(configuration: config)
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false

        func set(_ task: URLSessionDataTask) {
            let shouldCancel: Bool = lock.withLock {
                self.task = task
                return cancelled
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func cancel() {
            let current: URLSessionDataTask? = lock.withLock {
                cancelled = true
                return task
            }
            current?.cancel()
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        continuation.resume(throwing: KanteError.network("Non-HTTP response from server."))
                        return
                    }
                    continuation.resume(returning: (data ?? Data(), http))
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// High-level async interface covering all Kante engine RPCs used by the iOS app.
nonisolated protocol KanteAPI: Sendable {
    func getMeta() async throws -> Kante_V1_Meta
    func search(_ request: Kante_V1_SearchRequest) async throws -> Kante_V1_SearchResponse
    func reverse(_ request: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
    func plan(_ request: Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse
    func planWalk(_ request: Kante_V1_WalkRequest) async throws -> Kante_V1_Walk
    func departures(_ request: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse
    func getTrip(_ request: Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    func refresh(_ request: Kante_V1_RefreshRequest) async throws -> Kante_V1_RefreshResponse
    func vehicles(_ request: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse
}

/// Thread-safe client speaking `kante.v1.Engine` over gRPC-Web.
nonisolated final class KanteClient: KanteAPI, @unchecked Sendable {
    static let shared = KanteClient()

    /// Cache duration for `GetMeta` responses (12 hours).
    static let metaCacheTTL: TimeInterval = 12 * 3600
    /// Minimum backoff between failed `GetMeta` retries (30 seconds).
    static let metaRetryBackoff: TimeInterval = 30

    private let baseURL: URL?
    private let transport: KanteTransport
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    private var _isReachable = true
    private var _cachedMeta: Kante_V1_Meta?
    private var _metaFetchedAt: Date?
    private var _metaFailedAt: Date?

    init(
        baseURL: URL? = OwnServer.url,
        transport: KanteTransport = URLSessionKanteTransport(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.now = now
    }

    var isReachable: Bool {
        lock.withLock { _isReachable }
    }

    var cachedMeta: Kante_V1_Meta? {
        lock.withLock { _cachedMeta }
    }

    /// Returns cached engine metadata if fresh, otherwise fetches it with backoff on failure.
    @discardableResult
    func loadMetaIfNeeded(force: Bool = false) async -> Kante_V1_Meta? {
        let currentTime = now()
        let cached: Kante_V1_Meta? = lock.withLock {
            if !force, let meta = _cachedMeta, let at = _metaFetchedAt,
               currentTime.timeIntervalSince(at) < Self.metaCacheTTL
            {
                return meta
            }
            if !force, let failedAt = _metaFailedAt,
               currentTime.timeIntervalSince(failedAt) < Self.metaRetryBackoff
            {
                return _cachedMeta
            }
            return nil
        }
        if !force, let cached {
            return cached
        }
        do {
            let meta = try await getMeta()
            lock.withLock {
                _cachedMeta = meta
                _metaFetchedAt = now()
                _metaFailedAt = nil
            }
            return meta
        } catch {
            lock.withLock {
                _metaFailedAt = now()
            }
            return cachedMeta
        }
    }

    // MARK: - KanteAPI RPCs

    func getMeta() async throws -> Kante_V1_Meta {
        try await unary("GetMeta", Kante_V1_MetaRequest(), timeout: 5)
    }

    func search(_ request: Kante_V1_SearchRequest) async throws -> Kante_V1_SearchResponse {
        try await unary("Search", request, timeout: 6)
    }

    func reverse(_ request: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
        try await unary("Reverse", request, timeout: 6)
    }

    func plan(_ request: Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse {
        let timeout: TimeInterval = request.via.count > 1 ? 30 : 15
        return try await unary("Plan", request, timeout: timeout)
    }

    func planWalk(_ request: Kante_V1_WalkRequest) async throws -> Kante_V1_Walk {
        try await unary("PlanWalk", request, timeout: 10)
    }

    func departures(_ request: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        try await unary("Departures", request, timeout: 10)
    }

    func getTrip(_ request: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        try await unary("GetTrip", request, timeout: 10)
    }

    func refresh(_ request: Kante_V1_RefreshRequest) async throws -> Kante_V1_RefreshResponse {
        try await unary("Refresh", request, timeout: 10)
    }

    func vehicles(_ request: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        try await unary("Vehicles", request, timeout: 10)
    }

    // MARK: - Unary Call Execution

    private func unary<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: String,
        _ message: Req,
        timeout: TimeInterval
    ) async throws -> Res {
        guard let baseURL else {
            throw KanteError.off
        }
        let payload: Data
        do {
            payload = try message.serializedData()
        } catch {
            throw KanteError.decode("Failed to encode \(method) request: \(error.localizedDescription)")
        }

        let request = try GrpcWebCodec.buildRequest(
            baseURL: baseURL,
            method: method,
            payload: payload,
            timeout: timeout
        )

        do {
            try Task.checkCancellation()
            let (body, httpResponse) = try await transport.send(request)
            try Task.checkCancellation()
            try GrpcWebCodec.validateHTTPResponse(httpResponse)
            let framed = try GrpcWebCodec.decode(data: body)
            let decoded: Res
            do {
                decoded = try Res(serializedBytes: framed.message)
            } catch {
                throw KanteError.decode("Failed to decode \(method) response: \(error.localizedDescription)")
            }
            markReachable(true)
            return decoded
        } catch {
            let classified = classify(error)
            if case .grpc(let status, _) = classified, status.isRefused || status == .resourceExhausted {
                markReachable(true)
            } else if case .cancelled = classified {
                // Keep reachability unchanged on user/task cancellation.
            } else {
                markReachable(false)
            }
            throw classified
        }
    }

    private func markReachable(_ reachable: Bool) {
        lock.withLock {
            _isReachable = reachable
        }
    }

    private func classify(_ error: Error) -> KanteError {
        if let kante = error as? KanteError {
            return kante
        }
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return .cancelled
        }
        return .network(error.localizedDescription)
    }
}
