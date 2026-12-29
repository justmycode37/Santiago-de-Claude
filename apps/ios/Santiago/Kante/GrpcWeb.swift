import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Standard gRPC status codes returned in HTTP headers or gRPC-Web trailers.
nonisolated enum GrpcStatus: Int, Sendable, Equatable, Hashable {
    case ok = 0
    case cancelled = 1
    case unknown = 2
    case invalidArgument = 3
    case deadlineExceeded = 4
    case notFound = 5
    case alreadyExists = 6
    case permissionDenied = 7
    case resourceExhausted = 8
    case failedPrecondition = 9
    case aborted = 10
    case outOfRange = 11
    case unimplemented = 12
    case internalError = 13
    case unavailable = 14
    case dataLoss = 15
    case unauthenticated = 16

    /// Statuses where the engine answered cleanly and rejected the request parameters.
    var isRefused: Bool {
        switch self {
        case .invalidArgument, .notFound, .failedPrecondition, .outOfRange:
            return true
        default:
            return false
        }
    }

    var isOutsideTimetable: Bool {
        self == .outOfRange
    }
}

/// Typed failure returned by the Kante gRPC-Web client.
nonisolated enum KanteError: Error, Sendable, Equatable {
    case off
    case invalidURL(String)
    case insecureScheme(String)
    case network(String)
    case http(Int, String?)
    case grpc(GrpcStatus, String?)
    case framing(String)
    case decode(String)
    case cancelled

    var isOutsideTimetable: Bool {
        if case .grpc(let status, _) = self {
            return status.isOutsideTimetable
        }
        return false
    }

    var isRefused: Bool {
        if case .grpc(let status, _) = self {
            return status.isRefused
        }
        return false
    }

    var canRetry: Bool {
        switch self {
        case .off, .invalidURL, .insecureScheme, .cancelled:
            return false
        case .grpc(let status, _):
            return !status.isRefused
        case .network, .http, .framing, .decode:
            return true
        }
    }

    var diagnosticMessage: String {
        switch self {
        case .off:
            return "Kante engine URL is not configured."
        case .invalidURL(let raw):
            return "Invalid Kante URL: \(raw)"
        case .insecureScheme(let scheme):
            return "Refusing insecure scheme '\(scheme)' for non-local Kante server."
        case .network(let detail):
            return detail
        case .http(let code, let detail):
            return detail.map { "HTTP \(code): \($0)" } ?? "HTTP \(code)"
        case .grpc(let status, let detail):
            return detail.map { "gRPC \(status.rawValue): \($0)" } ?? "gRPC \(status.rawValue)"
        case .framing(let detail):
            return "gRPC-Web framing error: \(detail)"
        case .decode(let detail):
            return "Protobuf decode error: \(detail)"
        case .cancelled:
            return "Request cancelled."
        }
    }
}

/// Decoded gRPC-Web response consisting of a single protobuf payload and trailer map.
nonisolated struct GrpcWebResponse: Sendable, Equatable {
    let message: Data
    let trailers: [String: String]
}

/// Stateless gRPC-Web binary framing codec (uncompressed `application/grpc-web+proto`).
nonisolated enum GrpcWebCodec {
    /// Maximum allowed single message / response body size (16 MB).
    static let maxMessageBytes = 16 * 1024 * 1024

    static let contentType = "application/grpc-web+proto"
    static let dataFlag: UInt8 = 0x00
    static let trailerFlag: UInt8 = 0x80
    static let compressedMask: UInt8 = 0x01

    /// Validates that a Kante base URL uses HTTPS, allowing plain HTTP only for loopback hosts.
    static func validateBaseURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased() else {
            throw KanteError.invalidURL(url.absoluteString)
        }
        if scheme == "https" {
            guard let host = url.host, !host.isEmpty else {
                throw KanteError.invalidURL(url.absoluteString)
            }
            return
        }
        if scheme == "http", let host = url.host?.lowercased(), isLoopbackHost(host) {
            return
        }
        throw KanteError.insecureScheme(scheme)
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /// Encodes a serialized protobuf payload into a single uncompressed gRPC-Web data frame:
    /// 1 flag byte (0x00) + 4-byte big-endian length + payload bytes.
    static func encode(payload: Data) throws -> Data {
        guard payload.count <= maxMessageBytes else {
            throw KanteError.framing("Request payload exceeds \(maxMessageBytes) bytes.")
        }
        var body = Data(capacity: 5 + payload.count)
        body.append(dataFlag)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { raw in
            body.append(contentsOf: raw)
        }
        body.append(payload)
        return body
    }

    /// Builds a `URLRequest` targeting `kante.v1.Engine/<method>`.
    static func buildRequest(
        baseURL: URL,
        method: String,
        payload: Data,
        timeout: TimeInterval
    ) throws -> URLRequest {
        try validateBaseURL(baseURL)
        let endpoint = baseURL.appendingPathComponent("kante.v1.Engine/\(method)")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(contentType, forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
        request.httpBody = try encode(payload: payload)
        return request
    }

    /// Validates HTTP status code and trailers-only gRPC headers.
    static func validateHTTPResponse(_ response: HTTPURLResponse) throws {
        if let statusString = headerValue("grpc-status", in: response) {
            let trimmed = statusString.trimmingCharacters(in: .whitespaces)
            guard let code = Int(trimmed), (0 ... 16).contains(code) else {
                throw KanteError.framing("Invalid grpc-status header '\(trimmed)'.")
            }
            if code != 0 {
                let message = headerValue("grpc-message", in: response).map(decodePercentMessage)
                throw KanteError.grpc(GrpcStatus(rawValue: code) ?? .unknown, message)
            }
        }
        guard (200 ..< 300).contains(response.statusCode) else {
            throw KanteError.http(response.statusCode, nil)
        }
    }

    /// Decodes a unary gRPC-Web body containing a data frame and trailer frame.
    static func decode(data: Data) throws -> GrpcWebResponse {
        guard data.count <= maxMessageBytes else {
            throw KanteError.framing("Response exceeds \(maxMessageBytes) bytes.")
        }
        let bytes = Array(data)
        var offset = 0
        var messagePayload: Data?
        var trailers: [String: String] = [:]
        var sawTrailers = false

        while offset < bytes.count {
            guard bytes.count - offset >= 5 else {
                throw KanteError.framing("Truncated frame header.")
            }
            let flag = bytes[offset]
            if flag & compressedMask != 0 {
                throw KanteError.framing("Compressed gRPC-Web frames are not supported.")
            }
            let rawLength = (UInt64(bytes[offset + 1]) << 24)
                | (UInt64(bytes[offset + 2]) << 16)
                | (UInt64(bytes[offset + 3]) << 8)
                | UInt64(bytes[offset + 4])
            guard rawLength <= UInt64(maxMessageBytes) else {
                throw KanteError.framing("Frame length \(rawLength) exceeds limit.")
            }
            let length = Int(rawLength)
            let start = offset + 5
            let end = start + length
            guard end <= bytes.count else {
                throw KanteError.framing("Truncated frame body.")
            }
            let slice = Data(bytes[start ..< end])
            if flag == trailerFlag {
                guard !sawTrailers else {
                    throw KanteError.framing("Duplicate gRPC-Web trailers frame.")
                }
                sawTrailers = true
                for (key, value) in parseTrailers(slice) {
                    trailers[key] = value
                }
            } else if flag == dataFlag {
                guard !sawTrailers else {
                    throw KanteError.framing("Data frame received after trailers.")
                }
                guard messagePayload == nil else {
                    throw KanteError.framing("Multiple data frames in unary response.")
                }
                messagePayload = slice
            } else {
                throw KanteError.framing("Unknown gRPC-Web frame flag 0x\(String(flag, radix: 16)).")
            }
            offset = end
        }

        guard sawTrailers else {
            throw KanteError.framing("Missing gRPC-Web trailers frame.")
        }
        try verifyStatus(from: trailers)
        guard let messagePayload else {
            throw KanteError.framing("Missing gRPC-Web data frame.")
        }
        return GrpcWebResponse(message: messagePayload, trailers: trailers)
    }

    /// Parses a trailer frame body (`key: value\r\n...`) into lowercased keys.
    static func parseTrailers(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    /// Validates `grpc-status` in trailers: must be an integer in 0...16; non-zero throws `KanteError.grpc`.
    static func verifyStatus(from trailers: [String: String]) throws {
        guard let rawStatus = trailers["grpc-status"] else {
            throw KanteError.framing("Missing grpc-status in trailers.")
        }
        let trimmed = rawStatus.trimmingCharacters(in: .whitespaces)
        guard let code = Int(trimmed), (0 ... 16).contains(code) else {
            throw KanteError.framing("Invalid grpc-status '\(trimmed)' in trailers.")
        }
        if code != 0 {
            let message = trailers["grpc-message"].map(decodePercentMessage)
            throw KanteError.grpc(GrpcStatus(rawValue: code) ?? .unknown, message)
        }
    }

    /// Returns a `KanteError.grpc` if the trailers report a non-zero `grpc-status`.
    static func error(from trailers: [String: String]) -> KanteError? {
        guard let rawStatus = trailers["grpc-status"],
              let code = Int(rawStatus.trimmingCharacters(in: .whitespaces)),
              (0 ... 16).contains(code),
              code != 0
        else {
            return nil
        }
        let message = trailers["grpc-message"].map(decodePercentMessage)
        return KanteError.grpc(GrpcStatus(rawValue: code) ?? .unknown, message)
    }

    static func decodePercentMessage(_ raw: String) -> String {
        raw.removingPercentEncoding ?? raw
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        let needle = name.lowercased()
        for (key, value) in response.allHeaderFields {
            if let keyString = key as? String, keyString.lowercased() == needle {
                return value as? String
            }
        }
        return nil
    }
}
