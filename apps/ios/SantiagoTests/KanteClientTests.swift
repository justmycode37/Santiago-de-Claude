// LOGIC_TEST
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import SwiftProtobuf
import XCTest
@testable import Santiago

private nonisolated final class MockTransport: KanteTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { requests }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        return try await handler(request)
    }

    static func grpcOK<M: SwiftProtobuf.Message>(_ message: M, url: URL) throws -> (Data, HTTPURLResponse) {
        let dataFrame = try GrpcWebCodec.encode(payload: try message.serializedData())
        let trailers = Data("grpc-status: 0\r\n".utf8)
        var trailerFrame = Data([GrpcWebCodec.trailerFlag])
        var len = UInt32(trailers.count).bigEndian
        withUnsafeBytes(of: &len) { trailerFrame.append(contentsOf: $0) }
        trailerFrame.append(trailers)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (dataFrame + trailerFrame, response)
    }
}

private nonisolated final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

nonisolated final class KanteClientTests: XCTestCase {
    private let baseURL = URL(string: "https://kante.test.local:10000")!

    func testGetMetaAndSearchRoundTrip() async throws {
        let transport = MockTransport { req in
            let url = req.url!
            if url.path.hasSuffix("/GetMeta") {
                var meta = Kante_V1_Meta()
                meta.feedVersion = "2026.12"
                meta.validFrom = "2026-12-01"
                meta.validTo = "2027-12-11"
                return try MockTransport.grpcOK(meta, url: url)
            }
            if url.path.hasSuffix("/Search") {
                var place = Kante_V1_Place()
                place.id = "st:8507000"
                place.kind = .station
                place.name = "Bern"
                place.pos = GeoPoint.bern.kanteCoord
                var res = Kante_V1_SearchResponse()
                res.results = [place]
                return try MockTransport.grpcOK(res, url: url)
            }
            XCTFail("Unexpected endpoint \(url)")
            throw KanteError.network("unexpected")
        }

        let client = KanteClient(baseURL: baseURL, transport: transport)
        let meta = try await client.getMeta()
        XCTAssertEqual(meta.feedVersion, "2026.12")
        XCTAssertTrue(client.isReachable)

        var req = Kante_V1_SearchRequest()
        req.q = "Bern"
        let search = try await client.search(req)
        XCTAssertEqual(search.results.count, 1)
        XCTAssertEqual(search.results.first?.name, "Bern")
        XCTAssertEqual(transport.recordedRequests.count, 2)
    }

    func testAllNineRPCPathsMatchProtoService() async throws {
        let transport = MockTransport { req in
            let url = req.url!
            switch url.lastPathComponent {
            case "GetMeta": return try MockTransport.grpcOK(Kante_V1_Meta(), url: url)
            case "Search": return try MockTransport.grpcOK(Kante_V1_SearchResponse(), url: url)
            case "Reverse": return try MockTransport.grpcOK(Kante_V1_Place(), url: url)
            case "Plan": return try MockTransport.grpcOK(Kante_V1_PlanResponse(), url: url)
            case "PlanWalk": return try MockTransport.grpcOK(Kante_V1_Walk(), url: url)
            case "Departures": return try MockTransport.grpcOK(Kante_V1_DeparturesResponse(), url: url)
            case "GetTrip": return try MockTransport.grpcOK(Kante_V1_Trip(), url: url)
            case "Refresh": return try MockTransport.grpcOK(Kante_V1_RefreshResponse(), url: url)
            case "Vehicles": return try MockTransport.grpcOK(Kante_V1_VehiclesResponse(), url: url)
            default:
                XCTFail("Unknown method \(url.lastPathComponent)")
                throw KanteError.network("unknown")
            }
        }

        let client = KanteClient(baseURL: baseURL, transport: transport)
        _ = try await client.getMeta()
        _ = try await client.search(Kante_V1_SearchRequest())
        _ = try await client.reverse(Kante_V1_ReverseRequest())
        _ = try await client.plan(Kante_V1_PlanRequest())
        _ = try await client.planWalk(Kante_V1_WalkRequest())
        _ = try await client.departures(Kante_V1_DeparturesRequest())
        _ = try await client.getTrip(Kante_V1_TripRequest())
        _ = try await client.refresh(Kante_V1_RefreshRequest())
        _ = try await client.vehicles(Kante_V1_VehiclesRequest())

        let methods = transport.recordedRequests.map { $0.url?.path ?? "" }
        XCTAssertEqual(methods, [
            "/kante.v1.Engine/GetMeta",
            "/kante.v1.Engine/Search",
            "/kante.v1.Engine/Reverse",
            "/kante.v1.Engine/Plan",
            "/kante.v1.Engine/PlanWalk",
            "/kante.v1.Engine/Departures",
            "/kante.v1.Engine/GetTrip",
            "/kante.v1.Engine/Refresh",
            "/kante.v1.Engine/Vehicles",
        ])
    }

    func testNilBaseURLThrowsOff() async {
        let transport = MockTransport { _ in
            XCTFail("Should not invoke transport when baseURL is nil")
            throw KanteError.off
        }
        let client = KanteClient(baseURL: nil, transport: transport)
        do {
            _ = try await client.getMeta()
            XCTFail("Expected KanteError.off")
        } catch let error as KanteError {
            XCTAssertEqual(error, .off)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testRefusedErrorKeepsReachableWhileServerErrorMarksUnreachable() async {
        let transport = MockTransport { req in
            let url = req.url!
            if url.lastPathComponent == "Plan" {
                let res = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["grpc-status": "5", "grpc-message": "No%20route"]
                )!
                return (Data(), res)
            }
            let res = HTTPURLResponse(url: url, statusCode: 502, httpVersion: nil, headerFields: nil)!
            return (Data(), res)
        }

        let client = KanteClient(baseURL: baseURL, transport: transport)
        do {
            _ = try await client.plan(Kante_V1_PlanRequest())
            XCTFail("Expected refused error")
        } catch let error as KanteError {
            XCTAssertEqual(error, .grpc(.notFound, "No route"))
            XCTAssertTrue(client.isReachable)
        } catch {
            XCTFail("Unexpected \(error)")
        }

        do {
            _ = try await client.getMeta()
            XCTFail("Expected HTTP 502")
        } catch let error as KanteError {
            XCTAssertEqual(error, .http(502, nil))
            XCTAssertFalse(client.isReachable)
        } catch {
            XCTFail("Unexpected \(error)")
        }
    }

    func testLoadMetaCachesWithinTTL() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_767_000_000))
        let transport = MockTransport { req in
            var meta = Kante_V1_Meta()
            meta.feedVersion = "v1"
            return try MockTransport.grpcOK(meta, url: req.url!)
        }

        let client = KanteClient(
            baseURL: baseURL,
            transport: transport,
            now: { clock.now() }
        )

        let first = await client.loadMetaIfNeeded()
        let second = await client.loadMetaIfNeeded()
        XCTAssertEqual(first?.feedVersion, "v1")
        XCTAssertEqual(second?.feedVersion, "v1")
        XCTAssertEqual(transport.recordedRequests.count, 1)

        // Advance past 12h TTL -> fetches again.
        clock.advance(by: KanteClient.metaCacheTTL + 5)
        _ = await client.loadMetaIfNeeded()
        XCTAssertEqual(transport.recordedRequests.count, 2)
    }
}
