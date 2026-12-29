// LOGIC_TEST
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import XCTest
@testable import Santiago

nonisolated final class GrpcWebTests: XCTestCase {
    private func makeFrame(flag: UInt8, payload: Data) -> Data {
        var out = Data([flag])
        var len = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    func testEncodeAndDecodeRoundTripWithTrailers() throws {
        let payload = Data([0x0A, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F])
        let encoded = try GrpcWebCodec.encode(payload: payload)
        XCTAssertEqual(encoded.count, 5 + payload.count)
        XCTAssertEqual(encoded[0], 0x00)
        XCTAssertEqual(Array(encoded[1 ..< 5]), [0x00, 0x00, 0x00, 0x07])

        let trailers = Data("grpc-status: 0\r\ngrpc-message: OK\r\n".utf8)
        let body = encoded + makeFrame(flag: 0x80, payload: trailers)

        let decoded = try GrpcWebCodec.decode(data: body)
        XCTAssertEqual(decoded.message, payload)
        XCTAssertEqual(decoded.trailers["grpc-status"], "0")
        XCTAssertEqual(decoded.trailers["grpc-message"], "OK")
    }

    func testDecodeEmptyMessageFrameSucceeds() throws {
        let body = try GrpcWebCodec.encode(payload: Data())
            + makeFrame(flag: 0x80, payload: Data("grpc-status: 0\n".utf8))
        let decoded = try GrpcWebCodec.decode(data: body)
        XCTAssertTrue(decoded.message.isEmpty)
        XCTAssertEqual(decoded.trailers["grpc-status"], "0")
    }

    func testDecodeGrpcErrorInTrailersWithPercentEncoding() throws {
        let body = try GrpcWebCodec.encode(payload: Data([0x01]))
            + makeFrame(
                flag: 0x80,
                payload: Data("grpc-status: 11\r\ngrpc-message: Date%20outside%20timetable\r\n".utf8)
            )

        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard let kante = error as? KanteError else {
                return XCTFail("Expected KanteError, got \(error)")
            }
            XCTAssertEqual(kante, .grpc(.outOfRange, "Date outside timetable"))
            XCTAssertTrue(kante.isOutsideTimetable)
            XCTAssertTrue(kante.isRefused)
            XCTAssertFalse(kante.canRetry)
        }
    }

    func testDecodeTrailersOnlyErrorThrowsGrpcStatus() throws {
        let body = makeFrame(flag: 0x80, payload: Data("grpc-status: 5\r\ngrpc-message: Not%20found\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            XCTAssertEqual(error as? KanteError, .grpc(.notFound, "Not found"))
        }
    }

    func testDecodeRejectsMissingTrailers() throws {
        let body = try GrpcWebCodec.encode(payload: Data([0x01, 0x02]))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testDecodeRejectsMissingDataFrame() {
        let body = makeFrame(flag: 0x80, payload: Data("grpc-status: 0\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testDecodeRejectsMissingOrInvalidGrpcStatusAndDuplicateOrTrailingDataFrames() throws {
        let payload = try GrpcWebCodec.encode(payload: Data([0x01]))

        // Missing grpc-status in trailers
        let missingStatus = payload + makeFrame(flag: 0x80, payload: Data("grpc-message: ok\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: missingStatus)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error for missing status, got \(error)")
            }
        }

        // Non-numeric grpc-status
        let badStatus = payload + makeFrame(flag: 0x80, payload: Data("grpc-status: abc\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: badStatus)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error for invalid status, got \(error)")
            }
        }

        // Duplicate unary data frames
        let dupData = payload + payload + makeFrame(flag: 0x80, payload: Data("grpc-status: 0\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: dupData)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error for duplicate data, got \(error)")
            }
        }

        // Data frame after trailers
        let trailingData = payload + makeFrame(flag: 0x80, payload: Data("grpc-status: 0\r\n".utf8)) + payload
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: trailingData)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error for data after trailers, got \(error)")
            }
        }
    }

    func testDecodeRejectsCompressedDataFrame() {
        let body = makeFrame(flag: 0x01, payload: Data([0x1F, 0x8B]))
            + makeFrame(flag: 0x80, payload: Data("grpc-status: 0\r\n".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testDecodeRejectsCompressedTrailersFrame() throws {
        let body = try GrpcWebCodec.encode(payload: Data([0x01]))
            + makeFrame(flag: 0x81, payload: Data("grpc-status: 0".utf8))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testDecodeRejectsUnknownFlagByte() {
        let body = makeFrame(flag: 0x40, payload: Data([0x01]))
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: body)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testDecodeRejectsTruncatedHeaderAndBody() {
        for sample in [
            Data([0x00]),
            Data([0x00, 0x00, 0x00]),
            Data([0x00, 0x00, 0x00, 0x00, 0x05, 0x01, 0x02]),
            Data([0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]),
        ] {
            XCTAssertThrowsError(try GrpcWebCodec.decode(data: sample)) { error in
                guard case .framing? = error as? KanteError else {
                    return XCTFail("Expected framing error for \(sample.count)-byte sample, got \(error)")
                }
            }
        }
    }

    func testDecodeRejectsOversizedDeclaredLengthWithoutOOM() {
        var header = Data([0x00])
        var oversized = UInt32(GrpcWebCodec.maxMessageBytes + 1).bigEndian
        withUnsafeBytes(of: &oversized) { header.append(contentsOf: $0) }
        XCTAssertThrowsError(try GrpcWebCodec.decode(data: header)) { error in
            guard case .framing? = error as? KanteError else {
                return XCTFail("Expected framing error, got \(error)")
            }
        }
    }

    func testValidateBaseURLEnforcesHTTPSExceptLoopback() throws {
        XCTAssertNoThrow(try GrpcWebCodec.validateBaseURL(URL(string: "https://example.ch:10000")!))
        XCTAssertNoThrow(try GrpcWebCodec.validateBaseURL(URL(string: "http://localhost:8080")!))
        XCTAssertNoThrow(try GrpcWebCodec.validateBaseURL(URL(string: "http://127.0.0.1:8080")!))

        XCTAssertThrowsError(try GrpcWebCodec.validateBaseURL(URL(string: "http://example.ch:10000")!)) { error in
            XCTAssertEqual(error as? KanteError, .insecureScheme("http"))
        }
        XCTAssertThrowsError(try GrpcWebCodec.validateBaseURL(URL(string: "ftp://example.ch")!)) { error in
            XCTAssertEqual(error as? KanteError, .insecureScheme("ftp"))
        }
    }

    func testBuildRequestSetsGrpcWebHeadersAndMethodPath() throws {
        let req = try GrpcWebCodec.buildRequest(
            baseURL: URL(string: "https://kante.example.ch")!,
            method: "Plan",
            payload: Data([0xAA, 0xBB]),
            timeout: 15
        )
        XCTAssertEqual(req.url?.absoluteString, "https://kante.example.ch/kante.v1.Engine/Plan")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/grpc-web+proto")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "application/grpc-web+proto")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Grpc-Web"), "1")
        XCTAssertEqual(req.httpBody, Data([0x00, 0x00, 0x00, 0x00, 0x02, 0xAA, 0xBB]))
    }

    func testValidateHTTPResponseChecksHeadersAndStatusCodes() throws {
        let url = URL(string: "https://kante.example.ch/kante.v1.Engine/GetMeta")!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertNoThrow(try GrpcWebCodec.validateHTTPResponse(ok))

        let trailersOnlyError = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Grpc-Status": "3", "Grpc-Message": "Bad%20input"]
        )!
        XCTAssertThrowsError(try GrpcWebCodec.validateHTTPResponse(trailersOnlyError)) { error in
            XCTAssertEqual(error as? KanteError, .grpc(.invalidArgument, "Bad input"))
        }

        let serverError = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try GrpcWebCodec.validateHTTPResponse(serverError)) { error in
            XCTAssertEqual(error as? KanteError, .http(503, nil))
        }
    }

    func testMalformedRandomBuffersNeverCrash() {
        // Deterministic PRNG feeding arbitrary byte sequences through decode & trailer parser.
        var state: UInt64 = 0x5A17_1A60_C0DE_BEEF
        func nextByte() -> UInt8 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        }
        for len in [0, 1, 4, 5, 6, 12, 32, 128] {
            for _ in 0 ..< 16 {
                var bytes = [UInt8](repeating: 0, count: len)
                for i in 0 ..< len {
                    bytes[i] = nextByte()
                }
                let data = Data(bytes)
                _ = try? GrpcWebCodec.decode(data: data)
                _ = GrpcWebCodec.parseTrailers(data)
            }
        }
    }
}
