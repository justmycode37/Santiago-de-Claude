import Foundation

nonisolated extension URLSession {
    /// A file as the network brings it, piece by piece; nil when there is none, and as soon as it is known to be longer than `limit`.
    /// One that is not there after a minute is given up, however much still trickles in.
    func data(of url: URL, upTo limit: Int) async throws -> Data? {
        var body = Data()
        for try await part in parts(for: URLRequest(url: url), within: .seconds(60)) {
            switch part {
            case .response(let r):
                guard (r as? HTTPURLResponse)?.statusCode == 200, r.expectedContentLength <= Int64(limit) else { return nil }
                body.reserveCapacity(Int(max(r.expectedContentLength, 0)))
            case .data(let piece):
                guard body.count + piece.count <= limit else { return nil }
                body.append(piece)
            }
        }
        try Task.checkCancellation() // (then the pieces end as if the file did)
        return body
    }
}
