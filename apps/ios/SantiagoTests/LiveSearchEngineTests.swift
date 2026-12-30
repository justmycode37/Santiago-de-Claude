// LOGIC_TEST
import XCTest
@testable import Santiago

final class LiveSearchEngineTests: XCTestCase {
    /// Only metadata is allowed over the wire. Record every attempted request.
    private nonisolated final class Wire: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var _isOff = false, _asked: [String] = []
        static var isOff: Bool { get { lock.withLock { _isOff } } set { lock.withLock { _isOff = newValue } } }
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
            let meta = Kante_V1_Meta.with { $0.validFrom = "2026-12-01" }
            let answer = try! meta.serializedData()
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                cacheStoragePolicy: .notAllowed
            )
            client?.urlProtocol(self, didLoad: frame(0, answer) + frame(0x80, Data("grpc-status: 0\r\n".utf8)))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func client() -> KanteClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return KanteClient(
            baseURL: URL(string: "https://engine.test")!,
            session: URLSession(configuration: c)
        )
    }

    private let clock = StoppedClock()

    override func setUp() {
        clock.stop(for: self)
        (Wire.isOff, Wire.asked) = (true, [])
    }

    func testBackOnlineItIsAskedAgainAtOnce() async {
        let client = client(), engine = LiveSearchEngine(client)
        let none = await client.ready()
        XCTAssertNil(none)
        _ = try? await engine.search(.init(), quiet: false)
        XCTAssertFalse(engine.isAvailable)
        Wire.isOff = false
        let resting = await client.ready()
        XCTAssertNil(resting, "it rests for half a minute")
        engine.wake()
        XCTAssertFalse(engine.isAvailable)
        let meta = await client.ready()
        XCTAssertEqual(meta?.validFrom, "2026-12-01")
    }

    func testNoLocalSessionCannotSearchEvenWithAnAvailableServer() async {
        Wire.isOff = false
        let client = client(), engine = LiveSearchEngine(client)
        _ = await client.ready()
        _ = try? await engine.search(.with { $0.q = "Bern" }, quiet: false)
        _ = try? await engine.search(.with { $0.q = "Thun" }, quiet: true)
        _ = try? await engine.reverse(.with { $0.station = "st:Bern" })
        XCTAssertEqual(Wire.asked, ["GetMeta"])
        XCTAssertFalse(engine.isAvailable)
    }
}
