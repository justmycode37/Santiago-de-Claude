// LOGIC_TEST
import XCTest
@testable import Santiago

/// The engine's client as the search uses it: its rest after a failure, and what it can do once it is back (apps/web/src/engine.ts).
final class LiveSearchEngineTests: XCTestCase {
    /// The engine over the wire: it answers GetMeta and Search, refuses what it is asked, or nothing while it is off.
    private nonisolated final class Wire: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var _isOff = false, _refuses = false, _asked: [String] = []
        static var isOff: Bool { get { lock.withLock { _isOff } } set { lock.withLock { _isOff = newValue } } }
        static var refuses: Bool { get { lock.withLock { _refuses } } set { lock.withLock { _refuses = newValue } } }
        static var asked: [String] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func stopLoading() {}
        override func startLoading() {
            let method = request.url!.lastPathComponent
            Self.asked.append(method)
            if Self.isOff { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
            func frame(_ flag: UInt8, _ d: Data) -> Data {
                var n = UInt32(d.count).bigEndian
                return Data([flag]) + Data(bytes: &n, count: 4) + d
            }
            var meta = Kante_V1_Meta()
            meta.features = ["search-register", "search-names", "search-tags"]
            let answer = method == "GetMeta" ? try! meta.serializedData() : try! Kante_V1_SearchResponse()
                .serializedData()
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                cacheStoragePolicy: .notAllowed
            )
            let refused = Self.refuses && method != "GetMeta"
            client?.urlProtocol(
                self,
                didLoad: refused ? frame(0x80, Data("grpc-status: 3\r\ngrpc-message: q is too long\r\n".utf8))
                    : frame(0, answer) + frame(0x80, Data("grpc-status: 0\r\n".utf8))
            )
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func newEngine() -> LiveSearchEngine {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return LiveSearchEngine(KanteClient(
            baseURL: URL(string: "https://engine.test")!,
            session: URLSession(configuration: c)
        ))
    }

    private let clock = StoppedClock()

    override func setUp() {
        clock.stop(for: self)
        (Wire.isOff, Wire.refuses, Wire.asked) = (true, false, [])
    }

    func testBackOnlineItIsAskedAgainAtOnce() async {
        let engine = newEngine()
        let none = await engine.ready()
        XCTAssertNil(none)
        _ = try? await engine.search(.init(), quiet: false)
        XCTAssertFalse(engine.isAvailable)
        Wire.isOff = false
        let resting = await engine.ready()
        XCTAssertNil(resting, "it rests for half a minute")
        engine.wake()
        XCTAssertTrue(engine.isAvailable)
        let meta = await engine.ready()
        XCTAssertEqual(meta?.features.count, 3)
        XCTAssertTrue(engine.knowsNames, "nothing typed goes to swisstopo")
    }

    func testAnyAnswerAsksWhatItCanDo() async {
        let engine = newEngine()
        _ = await engine.ready()
        Wire.isOff = false
        _ = try? await engine.search(.init(), quiet: true)
        await eventually { engine.knowsNames }
        _ = try? await engine.search(.init(), quiet: true)
        XCTAssertEqual(Wire.asked.count { $0 == "GetMeta" }, 2, "asked once more, then known")
    }

    /// A refusal is an answer: it is not taken for "nothing found", the engine does not rest after it, and the public services are
    /// asked in its place, as on the web.
    func testARefusalIsNotAnEmptyAnswer() async throws {
        let engine = newEngine()
        (Wire.isOff, Wire.refuses) = (false, true)
        _ = await engine.ready()
        do {
            _ = try await engine.search(.init(), quiet: false)
            XCTFail("refused")
        } catch { XCTAssertEqual((error as? KanteError)?.reason, .refused) }
        XCTAssertTrue(engine.isAvailable)
        let memory = AnswerMemory(), bern = LatLon(lat: 46.948, lon: 7.4474)
        let rows = await KanteSearch.search("Bern", near: bern, engine: engine, memory: memory)
        XCTAssertNil(rows, "nil: swisstopo is asked")
        Wire.refuses = false
        let again = await KanteSearch.search("Bern", near: bern, engine: engine, memory: memory)
        XCTAssertEqual(again?.count, 0, "the refusal was not kept")
    }
}
