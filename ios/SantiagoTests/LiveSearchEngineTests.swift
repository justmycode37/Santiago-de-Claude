// LOGIC_TEST
import XCTest
@testable import Santiago

/// The engine's client as the search uses it: its rest after a failure, and what it can do once it is back (src/engine.ts).
final class LiveSearchEngineTests: XCTestCase {
    /// The engine over the wire: it answers GetMeta and Search, or nothing while it is off.
    private nonisolated final class Wire: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var _isOff = false, _asked: [String] = []
        static var isOff: Bool { get { lock.withLock { _isOff } } set { lock.withLock { _isOff = newValue } } }
        static var asked: [String] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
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
            let answer = method == "GetMeta" ? try! meta.serializedData() : try! Kante_V1_SearchResponse().serializedData()
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: frame(0, answer) + frame(0x80, Data("grpc-status: 0\r\n".utf8)))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func newEngine() -> LiveSearchEngine {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return LiveSearchEngine(KanteClient(baseURL: URL(string: "https://engine.test")!, session: URLSession(configuration: c)))
    }

    override func setUp() { (Wire.isOff, Wire.asked) = (true, []) }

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
        for _ in 0..<400 where !engine.knowsNames { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(engine.knowsNames)
        _ = try? await engine.search(.init(), quiet: true)
        XCTAssertEqual(Wire.asked.count { $0 == "GetMeta" }, 2, "asked once more, then known")
    }
}
