import Foundation
import SwiftProtobuf

/// Client for the Kante engine (engine/ in this repository): the team's journey planner with exact boarding points,
/// a multi-level walking network and live data. It speaks the engine's protobuf API (engine/proto/kante/v1/engine.proto,
/// generated into Kante/Generated/engine.pb.swift) over gRPC-Web, the same transport the web app uses.
///
/// Every call returns the engine's answer or throws a `KanteError`: `.off` (no engine configured), `.down` (no answer,
/// too slow, a failure of the engine or too busy) or `.refused` (the engine answered with a gRPC status such as
/// INVALID_ARGUMENT or NOT_FOUND: no route, an unknown station).
nonisolated final class KanteClient: @unchecked Sendable {
    #if DEBUG
        /// (`-santiago.engine.url https://…`: another one, such as one's own)
        static let defaultURL = UserDefaults.standard.string(forKey: "santiago.engine.url")
            .flatMap(URL.init(string:)) ?? OwnServer.url
    #else
        static let defaultURL = OwnServer.url
    #endif
    static let shared = KanteClient(local: LocalEngine.own(of: defaultURL))

    /// The engine's address; nil switches the engine off.
    var baseURL: URL?
    /// The engine in the app, where there is one, and the server beside it.
    let sides: EngineSides?
    private let session: URLSession
    private let lock = NSLock()
    private var _isUp = true
    /// False after a failed request, true again after any answer.
    var isUp: Bool { lock.withLock { _isUp } }
    private var _meta: Kante_V1_Meta?
    private var metaAt = -Double.infinity
    private var metaTask: Task<Kante_V1_Meta?, Never>?
    private var metaFailedAt = -Double.infinity
    /// After a failed ask the engine is not asked about itself again for this long (seconds).
    static let retryS = 30.0
    /// What it said is asked for again after this long (seconds): the timetable goes on, and the app may stay in memory for days.
    static let metaS = 12 * 3600.0
    /// A clock that is never set and goes on while the phone sleeps.
    private let clock: @Sendable () -> Double
    /// How long a whole answer may take (`limit(pause:)`).
    private let limit: @Sendable (TimeInterval) -> TimeInterval

    /// What the engine said of itself (the days its timetable has, its notices); nil until it has answered once.
    var knownMeta: Kante_V1_Meta? { lock.withLock { _meta } }

    /// What the engine says of itself: asked once and kept for half a day, asked again at the earliest 30 s after a failure. What it said before
    /// stays while no new answer comes.
    @discardableResult
    func ready() async -> Kante_V1_Meta? {
        let now = clock()
        let (task, kept): (Task<Kante_V1_Meta?, Never>?, Kante_V1_Meta?) = lock.withLock {
            if _meta != nil, now - metaAt < Self.metaS { return (nil, _meta) }
            if let t = metaTask { return (t, nil) }
            guard now - metaFailedAt >= Self.retryS else { return (nil, _meta) }
            let t = Task<Kante_V1_Meta?, Never> { [self] in
                let m = try? await meta(), now = clock(), kept = m == nil ? keptMeta() : nil
                return lock.withLock {
                    metaTask = nil
                    if let m { (_meta, metaAt) = (m, now) } else { (_meta, metaFailedAt) = (_meta ?? kept, now) }
                    return _meta
                }
            }
            metaTask = t
            return (t, nil)
        }
        return if let task { await task.value } else { kept }
    }

    /// How long a call may take in all, where `pause` is how long it waits for the next bytes: three times that, and at least 10 s. For a plan 45 s:
    /// its answer is 40 kB (Bern – Zürich) to 200 kB (Genève – St. Moritz), which comes in that time also at 5 kB a second, in a train at the edge of a
    /// cell. A connection that only trickles ends.
    static func limit(pause: TimeInterval) -> TimeInterval {
        max(10, pause * 3)
    }

    /// - Parameters: `limit` and `clock` are the tests' own
    init(
        baseURL: URL? = KanteClient.defaultURL,
        session: URLSession? = nil,
        local: LocalEngine? = nil,
        limit: @escaping @Sendable (TimeInterval) -> TimeInterval = { KanteClient.limit(pause: $0) },
        clock: @escaping @Sendable () -> Double = { AppClock.shared.steadyNow }
    ) {
        (self.limit, self.clock, sides) = (limit, clock, local.map { EngineSides($0, clock: clock) })
        self.baseURL = baseURL
        if let session { self.session = session } else {
            // nothing of a request (where you are, where you go) is kept on disk, and no cookie follows you
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.timeoutIntervalForRequest = 20
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    /// The device is online again: a failed `ready` is asked again at once.
    func wake() {
        lock.withLock { metaFailedAt = -.infinity }
        sides?.wake()
    }

    /// The engine in the app has opened: without the server there is what that said last.
    func localOpened() {
        guard knownMeta == nil else { return }
        lock.withLock { metaFailedAt = -.infinity }
        Task { await ready() }
    }

    /// Any answer says that the engine is there: what it says of itself is asked for now, when that is not known yet, or was asked long ago.
    private func mark(_ up: Bool) {
        let now = clock()
        let asks = lock.withLock {
            _isUp = up
            guard up, metaTask == nil else { return false }
            guard _meta == nil else { return now - metaAt >= Self.metaS && now - metaFailedAt >= Self.retryS }
            metaFailedAt = -.infinity
            return true
        }
        if asks { Task { await ready() } }
    }

    // MARK: - The engine's calls

    func meta() async throws -> Kante_V1_Meta {
        let m: Kante_V1_Meta = try await unary("GetMeta", Kante_V1_MetaRequest(), timeout: 4)
        sides?.local.keep(meta: try m.serializedData())
        return m
    }
    /// For the engine in the app while the server does not answer: what it said last, less its live data.
    private func keptMeta() -> Kante_V1_Meta? {
        guard let sides, sides.local.isReady, let kept = sides.local.meta,
              var m = try? Kante_V1_Meta(serializedBytes: kept) else { return nil }
        m.clearRealtime()
        return m
    }
    /// A likely next trip can use data already open on this device.
    func prepare(_ r: Kante_V1_PlanRequest) {
        guard let local = sides?.local, local.state == .open,
              let data = try? EngineTime.at(AppClock.shared.simS, r).serializedData() else { return }
        Task { await local.prepare(data) }
    }
    func search(_ r: Kante_V1_SearchRequest) async throws -> Kante_V1_SearchResponse {
        try await unary(
            "Search",
            r,
            timeout: 3
        )
    }
    func reverse(_ r: Kante_V1_ReverseRequest) async throws
        -> Kante_V1_Place
    {
        if !r.hasPos, r.station.hasPrefix("st:") { return try await unary("Reverse", r, timeout: 3) }
        return try await cached("CachedReverse", r)
    }
    /// Only a trip between public stops can go to the server. Check the full request again on every page and retry.
    func plan(_ r: Kante_V1_PlanRequest, linked: Bool = false) async throws -> Kante_V1_PlanResponse {
        var answer: Kante_V1_PlanResponse
        if r.stationsOnly && (linked || !r.choose.hasWanted) {
            answer = try await unary("Plan", r, timeout: Self.planPause(r))
        } else {
            answer = try await cached("CachedPlan", r, within: Self.cachedPlanS)
        }
        EngineLevels.put(&answer)
        return answer
    }
    /// The engine on this device says by itself when it has waited long enough for the ways without stairs (after 55 s).
    static let cachedPlanS = 60.0
    /// How long a plan may take to begin to answer: twice as long through several vias.
    static func planPause(_ r: Kante_V1_PlanRequest) -> TimeInterval {
        r.via.count > 1 ? 30 : 15
    }
    func planWalk(_ r: Kante_V1_WalkRequest) async throws -> Kante_V1_Walk {
        EngineLevels.put(right: try await cached("CachedWalk", r)) { EngineLevels.put(&$0) }
    }
    func reach(_ r: Kante_V1_ReachRequest) async throws -> Kante_V1_ReachResponse {
        try await unary("Reach", r)
    }
    func departures(_ r: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        EngineLevels
            .put(right: try await unary(
                "Departures",
                r
            )) { EngineLevels.put(&$0) }
    }
    /// The departures of the stops beside the phone: from the engine on this device, with the same delays and platforms as the server's
    /// (`live/now` holds all of them). The server is asked only while that one is not open, or has no live data.
    func nearbyDepartures(_ r: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        do {
            return EngineLevels
                .put(right: try await cached("CachedDepartures", r, liveOnly: true)) { EngineLevels.put(&$0) }
        } catch let e as KanteError where e.reason == .private || e.reason == .notYet {
            return try await departures(r)
        }
    }
    func trip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        EngineLevels.put(right: try await unary(
            "GetTrip",
            r
        )) { EngineLevels.put(&$0) }
    }
    /// Trips picked by a position, a join or a followed journey stay on this device.
    func cachedTrip(_ r: Kante_V1_TripRequest, liveOnly: Bool = false) async throws -> Kante_V1_Trip {
        EngineLevels.put(right: try await cached("CachedGetTrip", r, liveOnly: liveOnly)) { EngineLevels.put(&$0) }
    }
    /// For what is known already with its times: the timetable alone is no answer, the delay known last says more.
    private func live<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(_ method: String,
                                                                              _ r: Req) async throws -> Res
    {
        let (answer, isTimetable): (Res, Bool) = try await said(method, r, 8, isLiveOnly: true)
        guard !isTimetable else { throw KanteError(reason: .down, message: "Only the timetable is there") }
        return answer
    }
    /// `trip` for a ride whose times are known already.
    func liveTrip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        EngineLevels.put(right: try await live("GetTrip", r)) { EngineLevels.put(&$0) }
    }
    /// These journeys as they run now: their trains, and what each of them says by those (`Journey.asked`).
    func refresh(_ journeys: [Kante_V1_HeldJourney], localOnly: Bool = true) async throws -> Kante_V1_RefreshResponse {
        let r = Kante_V1_RefreshRequest.with { $0.journeys = journeys }
        var answer: Kante_V1_RefreshResponse
        if !localOnly, !journeys.isEmpty, journeys.allSatisfy(\.canRefreshOnline) {
            answer = try await live("Refresh", r)
        } else {
            answer = try await cached("CachedRefresh", r, liveOnly: true)
        }
        guard answer.realtime else { throw KanteError(reason: .down) }
        EngineLevels.put(&answer)
        return answer
    }
    func formation(_ r: Kante_V1_FormationRequest) async throws -> Kante_V1_Formation {
        try await unary(
            "GetFormation",
            r
        )
    }
    /// A box around the phone, a trip or a saved place stays on this device.
    func cachedVehicles(_ r: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        try await cached("CachedVehicles", r, liveOnly: true)
    }
    func vehicles(_ r: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        try await unary(
            "Vehicles",
            r
        )
    }
    func due(_ r: Kante_V1_DueRequest) async throws -> Kante_V1_DueResponse {
        // A station ID can come from the camera just as a coordinate can come from GPS.
        try await cached("CachedDue", r)
    }
    func identify(_ r: Kante_V1_IdentifyRequest) async throws -> Kante_V1_IdentifyResponse {
        try await cached("CachedIdentify", r)
    }
    func match(_ r: Kante_V1_MatchRequest) async throws -> Kante_V1_MatchResponse {
        try await cached("CachedMatch", r)
    }

    /// The live vehicles as a stream: one `VehiclesResponse` per update, until the task is cancelled.
    func streamVehicles(_ r: Kante_V1_StreamVehiclesRequest) -> AsyncThrowingStream<Kante_V1_VehiclesResponse, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.request("StreamVehicles", r, timeout: 3600)
                    var reader = GrpcWebFrameReader()
                    var buffer = [UInt8]()
                    var sawTrailers = false
                    let sent = AppClock.shared.steadyNow
                    for try await part in self.session.parts(for: request) {
                        guard case .data(let bytes) = part else {
                            if case .response(let r) = part { try self.check(r, sent: sent) }
                            continue
                        }
                        buffer.append(contentsOf: bytes)
                        for frame in try reader.feed(&buffer) {
                            switch frame {
                            case .data(let d):
                                continuation.yield(try Kante_V1_VehiclesResponse(serializedBytes: d))
                            case .trailers(let t):
                                sawTrailers = true
                                if let error = KanteError.from(trailers: t) { throw error }
                            }
                        }
                    }
                    try Task.checkCancellation()
                    // A stream cut off without its trailers (a proxy timeout, a restart, a network change) failed.
                    guard sawTrailers, buffer.isEmpty else { throw KanteError(
                        reason: .down,
                        message: "The answer was cut off"
                    ) }
                    self.mark(true)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch var k as KanteError where k.reason == .down && k.code == KanteError.resourceExhausted {
                    // Too many streams open: the engine is up and refuses this one stream, as the web app reads it.
                    k.reason = .refused
                    continuation.finish(throwing: self.classify(k))
                } catch {
                    continuation.finish(throwing: self.classify(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Session-only methods have no network transport, even on builds without a local engine.
    @concurrent private func cached<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: String, _ message: Req, liveOnly: Bool = false, within seconds: Double = 8
    ) async throws -> Res {
        guard let sides else { throw KanteError(reason: .private, stand: .unfit) }
        let payload = try EngineTime.at(AppClock.shared.simS, message).serializedData()
        return try await sides
            .cached(method, payload, liveOnly: liveOnly, within: seconds) { try Res(serializedBytes: $0) }
    }

    // MARK: - gRPC-Web

    private func request<M: SwiftProtobuf.Message>(_ method: String, _ message: M,
                                                   timeout: TimeInterval) throws -> URLRequest
    {
        try request(method, payload: EngineTime.at(AppClock.shared.simS, message).serializedData(), timeout: timeout)
    }
    private func request(_ method: String, payload: Data, timeout: TimeInterval) throws -> URLRequest {
        guard let baseURL else { throw KanteError(reason: .off) }
        var request = URLRequest(url: baseURL.appendingPathComponent("kante.v1.Engine/\(method)"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
        var body = Data([0])
        var length = UInt32(payload.count).bigEndian
        body.append(Data(bytes: &length, count: 4))
        body.append(payload)
        request.httpBody = body
        return request
    }

    private func check(_ response: URLResponse, sent: Double) throws {
        guard let http = response as? HTTPURLResponse else { throw KanteError(reason: .down) }
        AppClock.shared.note(header: http.value(forHTTPHeaderField: "Date"), sent: sent)
        // A trailers-only answer carries its status in the headers.
        if let status = http.value(forHTTPHeaderField: "grpc-status"), let code = Int(status), code != 0 {
            let message = http.value(forHTTPHeaderField: "grpc-message")?.removingPercentEncoding
            throw KanteError.status(code, message: message)
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw KanteError(reason: .down, message: "HTTP \(http.statusCode)")
        }
    }

    /// Never on the caller's actor: an answer is read and decoded beside the main thread, whoever asks.
    /// - Parameter timeout: the longest pause between two pieces of the answer; the whole of it has `limit`
    @concurrent private func unary<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: String, _ message: Req, timeout: TimeInterval = 8
    ) async throws -> Res {
        try await said(method, message, timeout).0
    }
    /// The answer, and whether it is by the timetable alone, without live data.
    @concurrent private func said<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: String,
        _ message: Req,
        _ timeout: TimeInterval,
        isLiveOnly: Bool = false
    ) async throws -> (Res, isTimetable: Bool) {
        let payload: Data = try EngineTime.at(AppClock.shared.simS, message).serializedData()
        guard let sides, baseURL != nil else { return (try await asked(method, payload, timeout), false) }
        let vias = (message as? Kante_V1_PlanRequest)?.via.count ?? 0
        return try await sides.answer(
            method,
            payload,
            vias: vias,
            isLiveOnly: isLiveOnly,
            read: { try Res(serializedBytes: $0) }
        ) { try await self.asked(method, payload, timeout) }
    }

    /// The server's answer.
    @concurrent private func asked<Res: SwiftProtobuf.Message>(
        _ method: String,
        _ payload: Data,
        _ timeout: TimeInterval
    ) async throws -> Res {
        do {
            let request = try request(method, payload: payload, timeout: timeout)
            // (read as it comes, so an answer longer than any the engine gives is dropped, not taken whole into memory)
            let limit = GrpcWebFrameReader.maxFrameBytes
            var buffer = [UInt8]()
            let sent = AppClock.shared.steadyNow
            for try await part in session.parts(for: request, within: .seconds(self.limit(timeout))) {
                switch part {
                case .response(let response):
                    try check(response, sent: sent)
                    guard response.expectedContentLength <= Int64(limit) else { throw KanteError(
                        reason: .down,
                        message: "The answer was too long"
                    ) }
                    buffer.reserveCapacity(Int(max(0, response.expectedContentLength)))
                case .data(let bytes):
                    guard buffer.count + bytes.count <= limit else { throw KanteError(
                        reason: .down,
                        message: "The answer was too long"
                    ) }
                    buffer.append(contentsOf: bytes)
                }
            }
            try Task.checkCancellation()
            var reader = GrpcWebFrameReader()
            var result: Res?
            var sawTrailers = false
            for frame in try reader.feed(&buffer) {
                switch frame {
                case .data(let d): result = try Res(serializedBytes: d)
                case .trailers(let t):
                    sawTrailers = true
                    if let error = KanteError.from(trailers: t) { throw error }
                }
            }
            // An answer without its trailers, or with half a frame left, was cut off.
            guard sawTrailers, buffer.isEmpty, let result else { throw KanteError(
                reason: .down,
                message: "The answer was cut off"
            ) }
            mark(true)
            return result
        } catch {
            throw classify(error)
        }
    }

    private func classify(_ error: Error) -> Error {
        if let k = error as? KanteError {
            if k.reason == .refused || k.code == KanteError.resourceExhausted { mark(true) }
            else if k.reason == .down { mark(false) }
            return k
        }
        if error is CancellationError { return error }
        if let u = error as? URLError, u.code == .cancelled { return CancellationError() }
        mark(false)
        return KanteError(reason: .down, message: error.localizedDescription)
    }
}

/// An answer as it comes in: what the server says of it, then its bytes in the pieces the network has them in.
nonisolated enum AnswerPart: Sendable { case response(URLResponse), data(Data) }

nonisolated extension URLSession {
    /// (`bytes(for:)` hands over one byte at a time)
    /// - Parameter within: the request ends after this long, however much still comes; nil for a stream, which has no end. (`timeoutInterval` counts
    ///   anew with every byte, and `timeoutIntervalForResource` is for the whole session.)
    func parts(for request: URLRequest, within: Duration? = nil,
               follows: (@Sendable (URL) -> Bool)? = nil) -> AsyncThrowingStream<AnswerPart, Error>
    {
        AsyncThrowingStream { continuation in
            let task = dataTask(with: request)
            task.delegate = PartsReader(continuation, follows)
            let timer = within.map { limit in
                Task {
                    if (try? await Task.sleep(for: limit, clock: .suspending)) !=
                        nil { continuation.finish(throwing: URLError(.timedOut)) }
                }
            }
            continuation.onTermination = { _ in
                timer?.cancel()
                task.cancel()
            }
            task.resume()
        }
    }
}

private nonisolated final class PartsReader: NSObject, URLSessionDataDelegate, Sendable {
    private let continuation: AsyncThrowingStream<AnswerPart, Error>.Continuation
    private let follows: (@Sendable (URL) -> Bool)?
    init(_ continuation: AsyncThrowingStream<AnswerPart, Error>.Continuation, _ follows: (@Sendable (URL) -> Bool)?) {
        (
            self.continuation,
            self.follows
        ) = (continuation, follows)
    }

    /// (One that is not followed is itself the answer: 301, 302 … With a handler, as Swift 6.3's compiler ends on the `async` form.)
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(follows.map { may in request.url.map(may) == true } ?? true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse) async -> URLSession.ResponseDisposition
    {
        continuation.yield(.response(response))
        return .allow
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation.finish(throwing: error)
    }
}

private nonisolated extension Kante_V1_HeldJourney {
    /// Held rides carry public stops and platform points, timing and walk lengths, never the traveller’s position.
    /// A newer engine may have added fields to its live assessment. Keep those on the phone.
    var canRefreshOnline: Bool {
        let empty = SwiftProtobuf.UnknownStorage()
        guard unknownFields == empty, legs.contains(where: { !$0.ride.tripID.isEmpty }) else { return false }
        for leg in legs {
            guard leg.unknownFields == empty, leg.walk.unknownFields == empty, leg.ride.unknownFields == empty
            else { return false }
        }
        func knownEnd(_ end: Kante_V1_StationWalk.End) -> Bool {
            end.unknownFields == empty && end.pos.unknownFields == empty
        }
        func known(_ change: Kante_V1_SaidChange) -> Bool {
            guard change.unknownFields == empty else { return false }
            guard change.hasStationWalk else { return true }
            let walk = change.stationWalk
            return walk.unknownFields == empty && knownEnd(walk.alight) && knownEnd(walk.board)
        }
        guard said.unknownFields == empty, known(said.first), said.changes.allSatisfy(known) else { return false }
        return said.rides.allSatisfy {
            $0.unknownFields == empty && $0.board.unknownFields == empty && $0.alight.unknownFields == empty
        }
    }
}

nonisolated extension Kante_V1_PlanRequest {
    var stationsOnly: Bool {
        func station(_ p: Kante_V1_PlaceRef, origin: Bool = false) -> Bool {
            p.id.hasPrefix("st:") && !p.hasPos && !p.hasName && !p.hasHeading && !p.hasQuay && (origin || !p.exact)
        }
        return from.exact && station(from, origin: true) && station(to)
            && via.allSatisfy { station($0.place) && $0.station.isEmpty }
    }
}

/// Why a call to the engine failed. What is said of it is up to who asked: `message` is for the log, not for a reader.
nonisolated struct KanteError: Error, Sendable {
    /// A private request needs data missing on this device. Retrying online would expose its places.
    /// `notYet`: the engine on this device is not open yet; the same question may have an answer later.
    enum Reason: Sendable { case off, down, refused, `private`, notYet }
    var reason: Reason
    /// (what one try missed on this device may be there the next time, but not where the engine cannot open)
    var canRetry: Bool { reason != .off && stand?.mayCome != false }
    /// The gRPC status code, when the engine answered with one.
    var code: Int?
    var message: String?
    /// Why the engine on this device did not answer, where it is not open.
    var stand: EngineStand?

    /// The day asked for is outside the timetable the engine has.
    var isOutsideTimetable: Bool { reason == .refused && code == Self.outOfRange }

    static let invalidArgument = 3, notFound = 5, resourceExhausted = 8, failedPrecondition = 9, outOfRange = 11

    static func status(_ code: Int, message: String?) -> KanteError {
        // RESOURCE_EXHAUSTED (asked too much) and the codes that mean a failure of the engine are no answer.
        let refused: Set<Int> = [invalidArgument, notFound, failedPrecondition, outOfRange]
        return KanteError(reason: refused.contains(code) ? .refused : .down, code: code, message: message)
    }

    static func from(trailers: [String: String]) -> KanteError? {
        guard let s = trailers["grpc-status"], let code = Int(s), code != 0 else { return nil }
        return status(code, message: trailers["grpc-message"]?.removingPercentEncoding)
    }
}

/// Splits a gRPC-Web body into its frames: a flag byte (0 data, 0x80 trailers), a 4-byte big-endian length, the bytes.
nonisolated struct GrpcWebFrameReader {
    enum Frame { case data(Data), trailers([String: String]) }

    /// The longest frame taken, and the longest whole answer of a call that has one (the engine's largest are a few
    /// MB). A frame says its length first, up to 4 GB: without a limit the stream would wait for all of it, in memory.
    static let maxFrameBytes = 64 * 1024 * 1024

    /// Takes every whole frame off the front of `buffer` and leaves a partial one there.
    mutating func feed(_ buffer: inout [UInt8]) throws -> [Frame] {
        var frames: [Frame] = []
        var offset = 0
        while buffer.count - offset >= 5 {
            let flag = buffer[offset]
            let length = Int(buffer[offset + 1]) << 24 | Int(buffer[offset + 2]) << 16 | Int(buffer[offset + 3]) << 8 |
                Int(buffer[offset + 4])
            guard length <= Self.maxFrameBytes
            else { throw KanteError(reason: .down, message: "The answer was too long") }
            guard buffer.count - offset - 5 >= length else { break }
            let bytes = Data(buffer[(offset + 5) ..< (offset + 5 + length)])
            if flag & 0x80 != 0 {
                var trailers: [String: String] = [:]
                // `isNewline`: "\r\n" is one Character, equal to neither "\r" nor "\n".
                for line in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    trailers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                frames.append(.trailers(trailers))
            } else {
                frames.append(.data(bytes))
            }
            offset += 5 + length
        }
        if offset > 0 { buffer.removeFirst(offset) }
        return frames
    }
}
