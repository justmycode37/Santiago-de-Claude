// LOGIC_TEST
import XCTest
@testable import Santiago

/// A photo is loaded in pieces and given up above its limit.
final class LimitedDataTests: XCTestCase {
    /// ".../200/40/3": status 200, three pieces of 40 bytes; "-3": and no end (a few bytes of unknown type would be held back until then); status 0: no network; "?said=500": what the answer says its length is; ".../302/40/1?to=other.test": sent on there.
    private nonisolated final class Wire: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!, n = url.pathComponents.compactMap { Int($0) }
            let said = url.query()?.split(separator: "=").last.map(String.init)
            if n[0] == 0 { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
            if n[0] == 302, let said {
                let to = URL(string: "https://\(said)/200/40/1")!, r = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": to.absoluteString]
                )!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: r)
                client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let type = ["image.test": "image/jpeg", "text.test": "text/html"][url.host() ?? ""] ?? "application/json"
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(url: url, statusCode: n[0], httpVersion: nil,
                                            headerFields: ["Content-Type": type].merging(
                                                said.map { ["Content-Length": $0] } ?? [:]
                                            ) { $1 })!,
                cacheStoragePolicy: .notAllowed
            )
            for i in 0 ..< abs(n[2]) { client?.urlProtocol(self, didLoad: Data(repeating: UInt8(i), count: n[1])) }
            if n[2] > 0 { client?.urlProtocolDidFinishLoading(self) }
        }
    }
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return URLSession(configuration: c)
    }()
    private func load(_ path: String, upTo limit: Int = 120) async throws -> Data? {
        try await session.data(of: URL(string: "https://photos.test/\(path)")!, upTo: limit)
    }

    func testThePiecesInTheirOrder() async throws {
        let whole = try await load("200/40/3")
        XCTAssertEqual(
            whole,
            Data(repeating: 0, count: 40) + Data(repeating: 1, count: 40) + Data(repeating: 2, count: 40),
            "as long as the limit is not too long"
        )
    }

    func testGivenUpAboveTheLimit() async throws {
        let long = try await load("200/40/4")
        XCTAssertNil(long, "more came than was allowed")
        let said = try await load("200/40/1?said=500")
        XCTAssertNil(said, "the answer says so before it comes")
    }

    func testNoFile() async throws {
        let none = try await load("404/40/1")
        XCTAssertNil(none)
        var said: Int?
        _ = try await session.data(of: URL(string: "https://photos.test/429/40/1")!, upTo: 120) { said = $0.statusCode }
        XCTAssertEqual(said, 429, "whoever asked is told why")
    }

    func testOnlyAPhoto() async throws {
        let photo = try await session.data(of: URL(string: "https://image.test/200/40/1")!, upTo: 120, kind: "image/"),
            page = try await session.data(
                of: URL(string: "https://text.test/200/40/1")!,
                upTo: 120,
                kind: "image/"
            )
        XCTAssertEqual(photo?.count, 40)
        XCTAssertNil(page, "somebody's page is none")
    }

    func testSentOnOnlyWhereItMay() async throws {
        func load(_ to: String, _ follows: (@Sendable (URL) -> Bool)?) async throws -> Int? {
            try await session.data(
                of: URL(string: "https://photos.test/302/40/1?to=\(to)")!,
                upTo: 120,
                follows: follows
            )?.count
        }
        let own: @Sendable (URL) -> Bool = { $0.host() == "more.test" }
        let any = try await load("other.test", nil), right = try await load("more.test", own), wrong = try await load(
            "other.test",
            own
        )
        XCTAssertEqual([any, right, wrong], [40, 40, nil])
    }

    private func answer(_ path: String, upTo limit: Int = 120) async throws -> (Data, URLResponse) {
        try await session.data(for: URLRequest(url: URL(string: "https://photos.test/\(path)")!), upTo: limit)
    }
    /// Why an answer does not come.
    private func failure(_ path: String) async -> URLError.Code? {
        do { _ = try await answer(path); return nil } catch { return (error as? URLError)?.code }
    }

    func testAnAnswerWithWhatTheServerSaysOfIt() async throws {
        for status in [200, 203, 404, 500] {
            let (body, response) = try await answer("\(status)/40/3")
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            XCTAssertEqual(
                body,
                Data(repeating: 0, count: 40) + Data(repeating: 1, count: 40) + Data(repeating: 2, count: 40),
                "as long as the limit is not too long"
            )
        }
    }

    func testAnAnswerAboveTheLimitFails() async {
        let long = await failure("200/40/4"), endless = await failure("200/4000/-4"),
            said = await failure("200/40/1?said=500")
        XCTAssertEqual(long, .dataLengthExceedsMaximum)
        XCTAssertEqual(endless, .dataLengthExceedsMaximum, "its end is not waited for")
        XCTAssertEqual(said, .dataLengthExceedsMaximum)
    }

    func testAnAnswerThatDoesNotComeFailsAsItAlwaysDid() async {
        let none = await failure("0/0/1")
        XCTAssertEqual(none, .notConnectedToInternet)
        let waiting = Task { await failure("200/40/-1") }
        try? await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        let cancelled = await waiting.value
        XCTAssertEqual(cancelled, .cancelled)
    }
}
