// LOGIC_TEST
import XCTest
@testable import Santiago

/// The station loader keeps only files that decode as the station asked for.
final class Station3DLoaderTests: XCTestCase {
    /// Answers every request with the body and MIME type set here.
    final class Stub: URLProtocol {
        nonisolated(unsafe) static var body = Data()
        nonisolated(unsafe) static var mime = "application/javascript"
        nonisolated(unsafe) static var requests = 0
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Stub.requests += 1
            let r = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": Stub.mime])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var dir: URL!
    private var loader: Station3DLoader!
    /// The made-up station, renamed to a key the catalogue knows.
    private let bern = Data(Station3DFixture.script.replacingOccurrences(of: #""key":"_fixture""#, with: #""key":"bern""#).utf8)
    private let portal = Data(#"<html><script>var cfg = {"portal": true};</script></html>"#.utf8)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        loader = Station3DLoader(session: URLSession(configuration: config), directory: dir)
        Stub.requests = 0
        Stub.mime = "application/javascript"
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testABadCachedFileIsReplaced() async throws {
        try portal.write(to: dir.appendingPathComponent("bern.js"))
        Stub.body = bern
        let m = try await loader.model("bern")
        XCTAssertEqual(m.key, "bern")
        XCTAssertEqual(Stub.requests, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("bern.js")), bern)
    }

    func testAGoodCachedFileIsUsed() async throws {
        try bern.write(to: dir.appendingPathComponent("bern.js"))
        _ = try await loader.model("bern")
        XCTAssertEqual(Stub.requests, 0)
    }

    /// The made-up station as one of the catalogue's, on disk.
    private func put(_ key: String) throws {
        try Data(Station3DFixture.script.replacingOccurrences(of: #""key":"_fixture""#, with: "\"key\":\"\(key)\"").utf8).write(to: dir.appendingPathComponent("\(key).js"))
    }
    private func inMemory(_ key: String) async -> Bool {
        // (not on disk any more and nothing for it on the web: what comes was in memory)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(key).js"))
        Stub.body = portal
        return (try? await loader.model(key)) != nil
    }

    func testShortOfMemoryTheStationOnScreenStays() async throws {
        for k in ["bern", "zurich"] { try put(k); _ = try await loader.model(k) }
        await loader.letGo(keeping: "bern")
        let bern = await inMemory("bern"), zurich = await inMemory("zurich")
        XCTAssertTrue(bern); XCTAssertFalse(zurich)
        await loader.letGo()
        let still = await inMemory("bern")
        XCTAssertFalse(still)
    }

    func testFewStationsAreKeptInMemory() async throws {
        let keys = Array(Station3DCatalog.index.keys.sorted().prefix(7))
        for k in keys { try put(k); _ = try await loader.model(k) }
        let last = await inMemory(keys[6]), second = await inMemory(keys[1]), first = await inMemory(keys[0])
        XCTAssertTrue(last); XCTAssertTrue(second); XCTAssertFalse(first)
    }

    func testAPortalPageIsNotKept() async {
        Stub.body = portal
        Stub.mime = "text/html"
        do { _ = try await loader.model("bern"); XCTFail("a portal page is not a station") } catch {}
        Stub.mime = "application/javascript"
        do { _ = try await loader.model("bern"); XCTFail("a portal page is not a station") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.js").path))
    }

    func testAnotherStationsFileIsNotKept() async {
        Stub.body = Data(Station3DFixture.script.utf8)   // key "_fixture", asked for "bern"
        do { _ = try await loader.model("bern"); XCTFail("the wrong station") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.js").path))
    }
}
