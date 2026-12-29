import Foundation

nonisolated extension URLSession {
    /// A file as the network brings it, piece by piece; nil when there is none, and as soon as it is known to be longer than `limit`.
    /// One that is not there after a minute is given up, however much still trickles in.
    /// - Parameters:
    ///   - kind: only a file of this kind ("image/")
    ///   - follows: where it may be sent on to; nil: anywhere
    ///   - refused: gets an answer that brings no file (404, 429 …)
    func data(
        of url: URL,
        upTo limit: Int,
        kind: String? = nil,
        follows: (@Sendable (URL) -> Bool)? = nil,
        refused: ((HTTPURLResponse) async -> Void)? = nil
    ) async throws -> Data? {
        var body = Data()
        for try await part in parts(for: URLRequest(url: url), within: .seconds(60), follows: follows) {
            switch part {
            case .response(let r):
                if let r = r as? HTTPURLResponse, r.statusCode != 200 { await refused?(r) }
                guard (r as? HTTPURLResponse)?.statusCode == 200, r.expectedContentLength <= Int64(limit),
                      kind.map({ r.mimeType?.lowercased().hasPrefix($0) == true }) ?? true else { return nil }
                body.reserveCapacity(Int(max(r.expectedContentLength, 0)))
            case .data(let piece):
                guard body.count + piece.count <= limit else { return nil }
                body.append(piece)
            }
        }
        try Task.checkCancellation() // (then the pieces end as if the file did)
        return body
    }

    /// An answer as `data(for:)` gives it, whatever its status, and failing as that does; one longer than `limit` fails as soon as that is known.
    /// (No time limit of its own: those of the request and of the session hold.)
    /// - Parameters:
    ///   - part: told how much of it is here (0 to 1), where the server says how long it is, at every hundredth
    ///   - began: told when the answer begins to come
    @concurrent func data(
        for request: URLRequest,
        upTo limit: Int,
        part: (@Sendable (Double) -> Void)? = nil,
        began: @Sendable () -> Void = {}
    ) async throws -> (Data, URLResponse) {
        var body = Data(), response: URLResponse?, told = 0
        for try await piece in parts(for: request) {
            switch piece {
            case .response(let r):
                guard r.expectedContentLength <= Int64(limit) else { throw URLError(.dataLengthExceedsMaximum) }
                body.reserveCapacity(Int(max(r.expectedContentLength, 0)))
                response = r
                began()
            case .data(let piece):
                guard body.count + piece.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                body.append(piece)
                if let part, let all = response?.expectedContentLength, all > 0 {
                    let now = Int(Double(body.count) / Double(all) * 100)
                    if now > told {
                        told = now
                        part(Double(now) / 100)
                    }
                }
            }
        }
        if Task.isCancelled { throw URLError(.cancelled) }
        guard let response else { throw URLError(.badServerResponse) }
        return (body, response)
    }
}
