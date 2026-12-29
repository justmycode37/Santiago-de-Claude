import Foundation

/// The app's one line to the engine, kept while it runs: opening it is what takes long, so what is asked next goes over the one that is open. A widget asks once
/// and is gone, and opens its own (`OutsideBoard.send`).
nonisolated enum WatchLine {
    /// The server takes 10 to 15 s to greet a new connection (#736), and the line is a new one again whenever the watch was asleep: whoever gives up before
    /// that has no answer all day.
    static let timeoutS = 30.0
    private static let session = OutsideBoard.session(timeoutS: timeoutS)

    /// From now on all that is asked with `OutsideBoard.send` goes over it.
    static func open() {
        OutsideBoard.line.withLock { $0 = send }
    }

    @Sendable static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var request = request
        request.timeoutInterval = timeoutS
        let (bytes, response) = try await session.bytes(for: request)
        do { return (try await OutsideBoard.whole(bytes, expected: response.expectedContentLength), response) } catch {
            bytes.task.cancel() // (what is too large is not loaded to its end: the session stays)
            throw error
        }
    }
}
