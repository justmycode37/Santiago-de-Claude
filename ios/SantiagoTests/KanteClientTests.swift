// LOGIC_TEST
import XCTest
@testable import Santiago

/// How long the engine's client waits, and what it keeps of what the engine said of itself.
final class KanteClientTests: XCTestCase {
    /// The engine over the wire, which can be slow or away.
    private nonisolated final class Wire: URLProtocol {
        struct State {
            var isOff = false
            /// Its answers come in this many pieces, one every 40 ms; nil: a byte at a time, without end.
            var pieces: Int? = 1
            var feature = "via"
            var asked: [String] = [], cancelled: [String] = []
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var _state = State()
        static var state: State { get { lock.withLock { _state } } set { lock.withLock { _state = newValue } } }
        private static func note(_ change: (inout State) -> Void) { lock.withLock { change(&_state) } }

        private let own = NSLock()
        private var _isOver = false
        private var isOver: Bool { get { own.withLock { _isOver } } set { own.withLock { _isOver = newValue } } }
        private var method: String { request.url!.lastPathComponent }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {
            if !isOver { Self.note { $0.cancelled.append(method) } }
            isOver = true
        }
        override func startLoading() {
            Self.note { $0.asked.append(method) }
            let state = Self.state
            if state.isOff {
                isOver = true
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/grpc-web+proto"])!, cacheStoragePolicy: .notAllowed)
            func frame(_ flag: UInt8, _ d: Data) -> Data { Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d }
            if method == "StreamVehicles" { return send { [update = frame(0, Data())] _ in update } }
            guard let pieces = state.pieces else { return send { _ in Data([0]) } }
            let meta = Kante_V1_Meta.with { $0.features = [state.feature] }, plan = Kante_V1_PlanResponse.with { $0.later = "p" }
            let whole = frame(0, (method == "GetMeta" ? try? meta.serializedData() : try? plan.serializedData()) ?? Data()) + frame(0x80, Data("grpc-status: 0\r\n".utf8))
            let size = whole.count / pieces + 1
            send { n in n * size < whole.count ? whole.subdata(in: n * size..<min(whole.count, (n + 1) * size)) : nil }
        }
        /// A piece every 40 ms until there is none, or nobody waits for it any more.
        private func send(_ n: Int = 0, _ piece: @escaping @Sendable (Int) -> Data?) {
            if isOver { return }
            guard let d = piece(n) else {
                isOver = true
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            client?.urlProtocol(self, didLoad: d)
            nonisolated(unsafe) let wire = self // (one piece after the other, and `isOver` has its lock)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) { wire.send(n + 1, piece) }
        }
    }

    private nonisolated final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _t = 1000.0
        var t: Double { get { lock.withLock { _t } } set { lock.withLock { _t = newValue } } }
    }
    private let clock = Clock()

    private func client(limit: Double = 20) -> KanteClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return KanteClient(baseURL: URL(string: "https://engine.test")!, session: URLSession(configuration: c), limit: { _ in limit }, clock: { [clock] in clock.t })
    }
    override func setUp() { Wire.state = .init() }

    // MARK: How long it waits

    /// A byte now and then keeps the pause short for ever: the whole answer has a limit too, and the request ends with it.
    func testAnAnswerThatOnlyTricklesEnds() async {
        Wire.state.pieces = nil
        let started = ContinuousClock.now
        do {
            _ = try await client(limit: 0.3).plan(.init())
            XCTFail("there was no answer")
        } catch { XCTAssertEqual((error as? KanteError)?.reason, .down) }
        XCTAssertLessThan(started.duration(to: .now), .seconds(5), "not the 15 s without a byte")
        await eventually { Wire.state.cancelled.contains("Plan") }
        XCTAssertTrue(Wire.state.cancelled.contains("Plan"), "nothing goes on in the background")
    }

    func testASlowAnswerIsWaitedFor() async throws {
        Wire.state.pieces = 6
        let answer = try await client().plan(.init())
        XCTAssertEqual(answer.later, "p")
    }

    func testTheLimitIsGenerous() {
        XCTAssertEqual([15, 8, 4, 2.5].map { KanteClient.limit(pause: $0) }, [45, 24, 12, 10])
    }

    /// The vehicles come for as long as the map is looked at.
    func testTheStreamHasNoLimit() async throws {
        var n = 0
        let started = ContinuousClock.now
        for try await _ in client(limit: 0.1).streamVehicles(.init()) {
            n += 1
            if n == 10 { break }
        }
        XCTAssertEqual(n, 10)
        XCTAssertGreaterThan(started.duration(to: .now), .milliseconds(200), "longer than the limit of the others")
    }

    // MARK: What the engine can do, and until when its timetable goes

    private var askedMeta: Int { Wire.state.asked.count { $0 == "GetMeta" } }

    func testWhatItSaysOfItselfIsAskedAgainAfterHalfADay() async {
        let c = client(), first = await c.ready()
        XCTAssertEqual(first?.features, ["via"])
        Wire.state.feature = "via_place"
        clock.t += KanteClient.metaS - 1
        let kept = await c.ready()
        XCTAssertEqual(kept?.features, ["via"])
        XCTAssertEqual(askedMeta, 1)
        clock.t += 1
        let new = await c.ready()
        XCTAssertEqual(new?.features, ["via_place"])
        XCTAssertEqual(askedMeta, 2)
    }

    func testTheOldOneStaysWhileNoNewOneComes() async {
        let c = client()
        await c.ready()
        clock.t += KanteClient.metaS
        Wire.state.isOff = true
        for _ in 0..<2 {
            let old = await c.ready()
            XCTAssertEqual(old?.features, ["via"])
        }
        XCTAssertTrue(c.has("via"))
        XCTAssertEqual(askedMeta, 2, "then it rests for half a minute")
        (Wire.state.isOff, Wire.state.feature) = (false, "via_place")
        clock.t += KanteClient.retryS
        let new = await c.ready()
        XCTAssertEqual(new?.features, ["via_place"])
    }

    /// Nobody asks for it by itself for days: any answer does.
    func testAnyAnswerAsksAgainForAnOldOne() async throws {
        let c = client()
        await c.ready()
        _ = try await c.plan(.init())
        XCTAssertEqual(askedMeta, 1)
        Wire.state.feature = "via_place"
        clock.t += KanteClient.metaS
        _ = try await c.plan(.init())
        await eventually { c.has("via_place") }
        XCTAssertTrue(c.has("via_place"))
        XCTAssertEqual(askedMeta, 2)
    }
}
