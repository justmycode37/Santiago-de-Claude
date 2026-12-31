// LOGIC_TEST
import XCTest
@testable import Santiago

/// The station loader keeps only files that decode as the station asked for.
final class Station3DLoaderTests: XCTestCase {
    /// Answers every request with the body, status and MIME type set here.
    final class Stub: URLProtocol {
        nonisolated(unsafe) static var body = Data()
        nonisolated(unsafe) static var mime = "application/javascript"
        nonisolated(unsafe) static var status = 200
        /// (a model asks for its companion too, for the floors: that one is not counted, and there is none but where a test says so)
        nonisolated(unsafe) static var requests = 0
        nonisolated(unsafe) static var hasCompanion = false
        /// (or it never comes)
        nonisolated(unsafe) static var companionHangs = false
        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func startLoading() {
            let isCompanion = request.url!.lastPathComponent.hasSuffix(".solid.js"),
                isThere = !isCompanion || Stub.hasCompanion
            if !isCompanion { Stub.requests += 1 }
            if isCompanion, Stub.companionHangs { return }
            let r = HTTPURLResponse(
                url: request.url!,
                statusCode: isThere ? Stub.status : 404,
                httpVersion: nil,
                headerFields: ["Content-Type": Stub.mime]
            )!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var dir: URL!
    private var loader: Station3DLoader!
    /// The made-up station, renamed to a key the catalogue knows.
    private let bern = Data(Station3DFixture.script.replacingOccurrences(
        of: #""key":"_fixture""#,
        with: #""key":"bern""#
    ).utf8)
    private let portal = Data(#"<html><script>var cfg = {"portal": true};</script></html>"#.utf8)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        loader = Station3DLoader(session: URLSession(configuration: config), directory: dir)
        Stub.requests = 0
        Stub.hasCompanion = false
        Stub.companionHangs = false
        Stub.status = 200
        Stub.mime = "application/javascript"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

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

    /// A file downloaded, and used last, so many days ago.
    private func old(_ name: String, days: Double, _ data: Data) throws {
        var file = dir.appendingPathComponent(name), v = URLResourceValues()
        try data.write(to: file)
        (v.contentModificationDate, v.contentAccessDate) = (
            Date(timeIntervalSinceNow: -days * 86400),
            Date(timeIntervalSinceNow: -days * 86400)
        )
        try file.setResourceValues(v)
    }
    private func there() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
    /// Days since a file was downloaded.
    private func age(_ name: String) throws -> Double {
        let v = try URL(fileURLWithPath: dir.appendingPathComponent(name).path)
            .resourceValues(forKeys: [.contentModificationDateKey])
        return -(try XCTUnwrap(v.contentModificationDate)).timeIntervalSinceNow / 86400
    }
    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return URLSession(configuration: config)
    }

    /// The station used every day stays, however long ago it was downloaded; and that day is not forgotten.
    func testAFileThatIsUsedIsNotAnOldOne() async throws {
        let size = bern.count
        try old("bern.js", days: 5, bern)
        try old("a.js", days: 3, Data(count: size))
        _ = try await loader.model("bern")
        XCTAssertEqual(Stub.requests, 0)
        XCTAssertEqual(try age("bern.js"), 5, accuracy: 0.1)
        Stub
            .body = Data(Station3DFixture.script
                .replacingOccurrences(of: #""key":"_fixture""#, with: #""key":"zurich""#).utf8)
        _ = try await Station3DLoader(session: session, directory: dir, limit: size * 14 / 5).model("zurich")
        XCTAssertEqual(try there(), ["bern.js", "zurich.js"])
    }

    /// Used or not, a week after its download a file is fetched again.
    func testAFileInUseIsStillFetchedAfterAWeek() async throws {
        try old("bern.js", days: 8, bern)
        Stub.body = bern
        nonisolated(unsafe) var fetch: (@Sendable () async -> Void)?
        _ = try await Station3DLoader(session: session, directory: dir, later: { fetch = $0 }).model("bern")
        XCTAssertEqual(Stub.requests, 0, "the old one is used at once")
        await (try XCTUnwrap(fetch))()
        XCTAssertEqual(try age("bern.js"), 0, accuracy: 0.1)
        XCTAssertEqual(Stub.requests, 1)
    }

    /// The other file of the station that is being opened stays, and so do the lists, whatever their age.
    func testTheStationBeingLoadedStaysWhole() async throws {
        try old("bern.js", days: 6, bern)
        try old("index.json", days: 6, Data(count: 100))
        try old("a.js", days: 1, bern)
        Stub.body = bern
        Stub.hasCompanion = true
        _ = try await Station3DLoader(session: session, directory: dir, limit: 10).solid("bern")
        XCTAssertEqual(try there(), ["bern.js", "bern.solid.js", "index.json"])
    }

    /// Over the limit the oldest go, down to four fifths of it, and the one that has just come stays.
    func testTheOldestFilesGoWhereThereAreTooMany() async throws {
        let session = session, size = bern.count
        Stub.body = bern
        for (name, days) in [("a.js", 3.0), ("b.js", 9), ("c.js", 1)] { try old(name, days: days, Data(count: size)) }
        // room for five: nothing goes
        _ = try await Station3DLoader(session: session, directory: dir, limit: size * 5).model("bern")
        XCTAssertEqual(try there(), ["a.js", "b.js", "bern.js", "c.js"])
        // room for three and a half: down to 2.8 of them
        try FileManager.default.removeItem(at: dir.appendingPathComponent("bern.js"))
        _ = try await Station3DLoader(session: session, directory: dir, limit: size * 7 / 2).model("bern")
        XCTAssertEqual(try there(), ["bern.js", "c.js"], "the two oldest")
        // one that is larger than all the room there is stays for as long as it is the newest
        try FileManager.default.removeItem(at: dir.appendingPathComponent("bern.js"))
        _ = try await Station3DLoader(session: session, directory: dir, limit: 10).model("bern")
        XCTAssertEqual(try there(), ["bern.js"])
    }

    /// The made-up station as one of the catalogue's, on disk.
    private func put(_ key: String) throws {
        try Data(Station3DFixture.script.replacingOccurrences(of: #""key":"_fixture""#, with: "\"key\":\"\(key)\"")
            .utf8).write(to: dir.appendingPathComponent("\(key).js"))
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
        // (nor by the map's engine, which reads the files itself)
        do { _ = try await loader.file("bern.js"); XCTFail("a portal page is not a station") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.js").path))
        Stub.body = bern
        let file = try? await loader.file("bern.js")
        XCTAssertEqual(file, bern)
    }

    /// The made-up station with one of its numbers changed.
    private func changed(_ number: String, to other: String) -> Data {
        let script = String(decoding: bern, as: UTF8.self)
        XCTAssertTrue(script.contains(number), number)
        return Data(script.replacingOccurrences(of: number, with: other).utf8)
    }

    func testAModelWithNumbersNoStationHasIsNotKept() async {
        for (number, other) in [
            (#"{"level":0,"kind":"plaza""#, #"{"level":1e19,"kind":"plaza""#),
            (#""id":1,"z":6"#, #""id":1,"z":1e18"#),
            (#""id":1,"z":6"#, #""id":0,"z":6"#),
            ("[0,-34,0]", "[1e10,-34,0]"),
            ("[0,-34,0]", "[4900,4900,0]"),
            (#""len":20.88"#, #""len":1e300"#),
            ("[-60,-50,60,24]", "[-60,-50,60,1e12]"),
            ("[7.4391,46.9488]", "[7.4391,90]")
        ] {
            Stub.body = changed(number, to: other)
            do { _ = try await loader.model("bern"); XCTFail(other) } catch { XCTAssertEqual(
                error as? Station3DLoader.LoadError,
                .offline,
                other
            ) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.js").path), other)
        }
    }

    /// The ways are laid on the companion's floors; without them the model is there all the same.
    func testAModelHasItsFloorsWhereTheyCanBeHad() async throws {
        Stub.body = bern
        let bare = try await loader.model("bern")
        XCTAssertNil(bare.solid)
        await loader.letGo()
        Stub.hasCompanion = true
        let whole = try await loader.model("bern")
        XCTAssertNotNil(whole.solid)
        XCTAssertEqual(try there(), ["bern.js", "bern.solid.js"])
    }

    /// On a slow network the walk through the station does not wait for its floors, and one that failed is not waited for again at once.
    func testAModelDoesNotWaitForItsFloors() async throws {
        Stub.body = bern
        Stub.companionHangs = true
        let from = ContinuousClock.now, slow = try await loader.model("bern")
        XCTAssertNil(slow.solid)
        XCTAssertLessThan(ContinuousClock.now - from, .seconds(6))
        XCTAssertEqual(Stub.requests, 1)
        // (the model itself is kept)
        _ = try await loader.model("bern")
        XCTAssertEqual(Stub.requests, 1)
    }

    func testACompanionWithNumbersNoStationHasIsNotKept() async {
        Stub.hasCompanion = true
        for (number, other) in [
            (#""id":1,"z":6"#, #""id":1,"z":1e18"#),
            (#""width":4}"#, #""width":4,"steps":9223372036854775807}"#),
            (#""width":4}"#, #""width":1e300}"#),
            (#""top":12"#, #""top":1e12"#),
            (#""xy":[-3,-14]"#, #""xy":[-3,1e11]"#)
        ] {
            Stub.body = changed(number, to: other)
            do { _ = try await loader.solid("bern"); XCTFail(other) } catch { XCTAssertEqual(
                error as? Station3DLoader.LoadError,
                .offline,
                other
            ) }
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.solid.js").path),
                other
            )
        }
    }

    func testACachedFileWithNumbersNoStationHasIsReplaced() async throws {
        let file = dir.appendingPathComponent("bern.js")
        try changed(#""len":20.88"#, to: #""len":1e300"#).write(to: file)
        Stub.body = bern
        let m = try await loader.model("bern")
        XCTAssertEqual(m.graph.edges.first?.len, 20.88)
        XCTAssertEqual(Stub.requests, 1)
        XCTAssertEqual(try Data(contentsOf: file), bern)
    }

    func testAFileOfAnyRealSizeIsReadAndALongerOneIsNot() async throws {
        let file = dir.appendingPathComponent("bern.js"), most = Station3DLoader.maxBytes
        // (what follows the station in its script is passed over)
        Stub.body = bern + Data(repeating: 0x20, count: most + 1 - bern.count)
        do { _ = try await loader.model("bern"); XCTFail("too long") } catch { XCTAssertEqual(
            error as? Station3DLoader.LoadError,
            .offline
        ) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        Stub.body.removeLast()
        let m = try await loader.model("bern")
        XCTAssertEqual(m.key, "bern")
        XCTAssertEqual(try Data(contentsOf: file).count, most)
    }

    func testNoFileIsNoStationAndABrokenServerSaysSo() async {
        Stub.body = portal
        for (status, want) in [(404, .unknownStation), (500, .download("HTTP 500")), (
            203,
            .download("HTTP 203")
        )] as [(Int, Station3DLoader.LoadError)] {
            Stub.status = status
            do { _ = try await loader.model("bern"); XCTFail("\(status)") } catch { XCTAssertEqual(
                error as? Station3DLoader.LoadError,
                want
            ) }
        }
    }

    /// A pack with one made-up layout: two levels and the stairs between them.
    private func pack(levels: String = "0,1", stairs: String = "0,1", label: String = "0,5") -> Data {
        Data(#"{"built":"2026-12-09","stations":{"8500016":{"name":"Test","origin":[7.5,47],"bbox":[-50,-20,50,20],"levels":[\#(levels)],"slabs":[],"tracks":[],"rooms":[],"walls":[],"stairs":[[\#(stairs),[[0,0],[10,0]],"stairs"]],"lifts":[],"labels":[[\#(label),0,"1",""]],"evidence":[]}}}"#
            .utf8)
    }

    func testALayoutWithLevelsNoStationHasIsNone() throws {
        let (model, solid) = try StationLayout.decode(pack(), uic: "8500016")
        XCTAssertEqual(model.levels.map(\.z), [0, 4.5])
        XCTAssertEqual(solid.connectors.map(\.steps), [26])
        XCTAssertTrue(StationScriptPayload.accepts(model) && StationScriptPayload.accepts(solid))
        XCTAssertThrowsError(try StationLayout.decode(pack(stairs: "0,1e300"), uic: "8500016"))
        XCTAssertThrowsError(try StationLayout.decode(pack(stairs: "-1e19,0"), uic: "8500016"))
        XCTAssertThrowsError(try StationLayout.decode(pack(levels: "0,1e300"), uic: "8500016"))
    }

    func testALayoutWithNumbersNoStationHasIsNotKept() async throws {
        let file = dir.appendingPathComponent("layouts-85000.json").path
        for bad in [pack(stairs: "0,1e300"), pack(label: "0,1e12"), pack(levels: "0,0")] {
            Stub.body = bad
            do { _ = try await loader.model("rail-8500016"); XCTFail("no such station") } catch { XCTAssertEqual(
                error as? Station3DLoader.LoadError,
                .offline
            ) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        }
        Stub.body = pack()
        let m = try await loader.model("rail-8500016")
        XCTAssertEqual(m.name, "Test")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file))
    }

    func testAnotherStationsFileIsNotKept() async {
        Stub.body = Data(Station3DFixture.script.utf8) // key "_fixture", asked for "bern"
        do { _ = try await loader.model("bern"); XCTFail("the wrong station") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bern.js").path))
    }
}
