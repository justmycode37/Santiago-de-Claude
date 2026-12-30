import Foundation
import SwiftProtobuf

/// The local Rust session answers engine queries. The network client can only
/// request public metadata and train formations.
nonisolated final class KanteClient: @unchecked Sendable {
    #if DEBUG
        /// (`-santiago.engine.url https://…`: another one, such as one's own)
        static let defaultURL = UserDefaults.standard.string(forKey: "santiago.engine.url")
            .flatMap(URL.init(string:)) ?? OwnServer.url
    #else
        static let defaultURL = OwnServer.url
    #endif
    static let shared = KanteClient(local: LocalEngine.own(of: defaultURL))

    /// A nil address disables metadata and formation requests.
    private let baseURL: URL?
    let queries: LocalQueries?
    var local: LocalEngine? { queries?.local }
    private let session: URLSession
    private let lock = NSLock()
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

    /// Bound the whole response as well as each pause between bytes.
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
        (self.limit, self.clock, queries) = (limit, clock, local.map { LocalQueries($0) })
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
        if let local { Task { await local.again(atOnce: true) } }
    }

    /// The engine in the app has opened: without the server there is what that said last.
    func localOpened() {
        guard knownMeta == nil else { return }
        lock.withLock { metaFailedAt = -.infinity }
        Task { await ready() }
    }

    /// Any answer says that the engine is there: what it says of itself is asked for now, when that is not known yet, or was asked long ago.
    private func receivedReply() {
        let now = clock()
        let asks = lock.withLock {
            guard metaTask == nil else { return false }
            guard _meta == nil else { return now - metaAt >= Self.metaS && now - metaFailedAt >= Self.retryS }
            metaFailedAt = -.infinity
            return true
        }
        if asks { Task { await ready() } }
    }

    // MARK: - The engine's calls

    func meta() async throws -> Kante_V1_Meta {
        let m: Kante_V1_Meta = try await remote(.meta, Kante_V1_MetaRequest(), timeout: EnginePolicy.metaS)
        local?.keep(meta: try m.serializedData())
        return m
    }
    /// For the engine in the app while the server does not answer: what it said last, less its live data.
    private func keptMeta() -> Kante_V1_Meta? {
        guard let local, local.isReady, let kept = local.meta,
              var m = try? Kante_V1_Meta(serializedBytes: kept) else { return nil }
        m.clearRealtime()
        return m
    }
    /// A likely next trip can use data already open on this device.
    func prepare(_ r: Kante_V1_PlanRequest) {
        guard let local, local.state == .open,
              let data = try? EngineTime.at(AppClock.shared.simS, r).serializedData() else { return }
        Task { await local.prepare(data) }
    }
    func search(_ r: Kante_V1_SearchRequest) async throws -> Kante_V1_SearchResponse {
        try await query("Search", r)
    }
    func reverse(_ r: Kante_V1_ReverseRequest) async throws
        -> Kante_V1_Place
    {
        struct Lookup: Encodable { var id: String, positioned: Bool }
        let lookup = Lookup(id: r.station, positioned: r.hasPos)
        if r.unknownFields == SwiftProtobuf.UnknownStorage(), Rules.ask(.privacy, ["reverse": lookup]) == true {
            return try await query("Reverse", r)
        }
        return try await query(EnginePolicy.cachedReverse, r)
    }
    /// Only a public station selection may fetch additional data files for the route.
    func plan(_ r: Kante_V1_PlanRequest, linked: Bool = false,
              localOnly: Bool = false) async throws -> Kante_V1_PlanResponse
    {
        let method = !localOnly && r.canFetchPlanFiles(linked: linked) ? "Plan" : EnginePolicy.cachedPlan
        var answer: Kante_V1_PlanResponse = try await query(method, r, within: EnginePolicy.localPlanS)
        EngineLevels.put(&answer)
        return answer
    }
    func planWalk(_ r: Kante_V1_WalkRequest) async throws -> Kante_V1_Walk {
        EngineLevels.put(right: try await query(EnginePolicy.cachedWalk, r)) { EngineLevels.put(&$0) }
    }
    func reach(_ r: Kante_V1_ReachRequest) async throws -> Kante_V1_ReachResponse {
        try await query("Reach", r)
    }
    func departures(_ r: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        EngineLevels
            .put(right: try await query("Departures", r)) { EngineLevels.put(&$0) }
    }
    /// The departures of the stops beside the phone: from the engine on this device, with the same delays and platforms as the server's
    /// (`live/now` holds all of them), and without live data by the timetable (`realtime` says which). Nobody else is asked, whatever comes of it.
    func nearbyDepartures(_ r: Kante_V1_DeparturesRequest) async throws -> Kante_V1_DeparturesResponse {
        EngineLevels
            .put(right: try await query(EnginePolicy.cachedDepartures, r, waits: false)) { EngineLevels.put(&$0) }
    }
    func trip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        EngineLevels.put(right: try await query("GetTrip", r)) { EngineLevels.put(&$0) }
    }
    /// Trips picked by a position, a join or a followed journey stay on this device.
    func cachedTrip(_ r: Kante_V1_TripRequest, liveOnly: Bool = false) async throws -> Kante_V1_Trip {
        EngineLevels
            .put(right: try await query(EnginePolicy.cachedGetTrip, r, liveOnly: liveOnly)) { EngineLevels.put(&$0) }
    }
    /// `trip` for a ride whose times are known already.
    func liveTrip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        EngineLevels.put(right: try await query("GetTrip", r, liveOnly: true)) { EngineLevels.put(&$0) }
    }
    /// These journeys as they run now: their trains, and what each of them says by those (`Journey.asked`).
    func refresh(_ journeys: [Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse {
        let r = Kante_V1_RefreshRequest.with { $0.journeys = journeys }
        // The session can wake a kept timetable for held rides while the phone is locked.
        var answer: Kante_V1_RefreshResponse = try await query(EnginePolicy.cachedRefresh, r, liveOnly: true)
        guard answer.realtime else { throw KanteError(reason: .down) }
        EngineLevels.put(&answer)
        return answer
    }
    func formation(_ r: Kante_V1_FormationRequest) async throws -> Kante_V1_Formation {
        try await remote(.formation, r)
    }
    /// A box around the phone, a trip or a saved place stays on this device.
    func cachedVehicles(_ r: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        try await query(EnginePolicy.cachedVehicles, r, liveOnly: true)
    }
    func vehicles(_ r: Kante_V1_VehiclesRequest) async throws -> Kante_V1_VehiclesResponse {
        try await query("Vehicles", r, liveOnly: true)
    }
    func due(_ r: Kante_V1_DueRequest) async throws -> Kante_V1_DueResponse {
        // A station ID can come from the camera just as a coordinate can come from GPS.
        try await query(EnginePolicy.cachedDue, r)
    }
    func identify(_ r: Kante_V1_IdentifyRequest) async throws -> Kante_V1_IdentifyResponse {
        try await query(EnginePolicy.cachedIdentify, r)
    }
    func match(_ r: Kante_V1_MatchRequest) async throws -> Kante_V1_MatchResponse {
        try await query(EnginePolicy.cachedMatch, r)
    }

    /// Session-only methods have no network transport, even on builds without a local engine.
    /// - Parameter seconds: longer than the session itself takes to say why there is no answer (8 s; a plan 55 s)
    @concurrent private func query<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: String, _ message: Req, liveOnly: Bool = false, within seconds: Double = EnginePolicy.localQueryS,
        waits: Bool = true
    ) async throws -> Res {
        guard let queries else { throw KanteError(reason: .private, stand: .unfit) }
        let payload = try EngineTime.at(AppClock.shared.simS, message).serializedData()
        return try await queries
            .call(method, payload, liveOnly: liveOnly, within: seconds, waits: waits) { try Res(serializedBytes: $0) }
    }

    // MARK: - gRPC-Web

    private enum Service: String, Sendable {
        case meta = "GetMeta", formation = "GetFormation"
    }
    private func request(_ method: Service, payload: Data, timeout: TimeInterval) throws -> URLRequest {
        guard let baseURL else { throw KanteError(reason: .off) }
        var request = URLRequest(url: baseURL.appendingPathComponent("kante.v1.Engine/\(method.rawValue)"))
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

    @concurrent private func remote<Req: SwiftProtobuf.Message, Res: SwiftProtobuf.Message>(
        _ method: Service, _ message: Req, timeout: TimeInterval = EnginePolicy.rpcS
    ) async throws -> Res {
        do {
            let payload = try message.serializedData()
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
            receivedReply()
            return result
        } catch {
            throw classify(error)
        }
    }

    private func classify(_ error: Error) -> Error {
        if let k = error as? KanteError {
            if k.reason == .refused || k.code == KanteError.resourceExhausted { receivedReply() }
            return k
        }
        if error is CancellationError { return error }
        if let u = error as? URLError, u.code == .cancelled { return CancellationError() }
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

nonisolated extension Kante_V1_PlanRequest {
    /// Checks the shape only. A wanted ride additionally requires an incoming link at dispatch.
    var stationsOnly: Bool { canFetchPlanFiles(linked: true) }

    /// Only the selection owner can attest provenance. iOS currently attests station IDs and incoming links.
    func canFetchPlanFiles(linked: Bool) -> Bool {
        eligible(for: linked ? .link : .stations)
    }

    enum PlanGrant: String, Decodable { case stations, link, directory }

    func eligible(for grant: PlanGrant) -> Bool {
        let empty = SwiftProtobuf.UnknownStorage()
        guard unknownFields == empty, options.unknownFields == empty, choose.unknownFields == empty,
              choose.wanted.unknownFields == empty, choose.shown.unknownFields == empty,
              choose.shown.offers.allSatisfy({ $0.unknownFields == empty }),
              choose.shown.changes.allSatisfy({ $0.unknownFields == empty }) else { return false }
        struct Endpoint: Encodable {
            var id: String, exact: Bool, positioned: Bool, extra: Bool
        }
        struct Plan: Encodable {
            var source: String, from: Endpoint, to: Endpoint, via: [Endpoint], wanted: Bool
        }
        func point(_ p: Kante_V1_PlaceRef, legacy: Bool = false) -> Endpoint {
            Endpoint(id: p.id, exact: p.exact, positioned: p.hasPos,
                     extra: legacy || p.hasName || p.hasHeading || p.hasQuay || p.unknownFields != empty
                         || p.pos.unknownFields != empty)
        }
        let stops = via.map { point($0.place, legacy: !$0.station.isEmpty || $0.unknownFields != empty) }
        let plan = Plan(source: grant.rawValue, from: point(from), to: point(to),
                        via: stops, wanted: choose.hasWanted)
        return Rules.ask(.privacy, ["plan": plan]) == true
    }
}

/// Why a call to the engine failed. What is said of it is up to who asked: `message` is for the log, not for a reader.
nonisolated struct KanteError: Error, Sendable {
    /// A local request needs data missing on this device. No query is ever forwarded.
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
