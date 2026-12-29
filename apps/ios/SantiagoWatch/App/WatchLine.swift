import Foundation

/// The app's one line to the engine, kept while it runs: opening it is what takes long, so what is asked next goes over the one that is open. A widget asks once
/// and is gone, and opens its own (`OutsideBoard.send`).
nonisolated enum WatchLine {
    /// The server takes 10 to 15 s to greet a new connection (#736), and the line is a new one again whenever the watch was asleep: whoever gives up before
    /// that has no answer all day.
    static let timeoutS = 30.0
    private static let session = OutsideBoard.session(timeoutS: timeoutS)

    /// From now on all that is asked with `OutsideBoard.send` goes over it, and each answer says what time it is: nobody else on the watch looks.
    /// - Parameters:
    ///   - store: it keeps how far the watch's clock is off
    ///   - moved: that was found to be something else than before
    static func open(_ store: OutsideStore, moved: @escaping @Sendable () -> Void) {
        OutsideBoard.line.withLock { line in
            line = { request in try await send(request, store, moved) }
        }
    }

    private static func send(_ request: URLRequest, _ store: OutsideStore,
                             _ moved: @Sendable () -> Void) async throws -> (Data, URLResponse)
    {
        var request = request
        request.timeoutInterval = timeoutS
        let sent = PhoneClock.steady, (bytes, response) = try await session.bytes(for: request)
        if compare(response, tookS: PhoneClock.steady - sent, store) { moved() }
        do { return (try await OutsideBoard.whole(bytes, expected: response.expectedContentLength), response) } catch {
            bytes.task.cancel() // (what is too large is not loaded to its end: the session stays)
            throw error
        }
    }

    /// The watch's clock beside the engine's. How long it took is measured by a clock that nobody sets meanwhile; what was slow says nothing (`WatchTripRules.clockError`).
    private static func compare(_ response: URLResponse, tookS: Double, _ store: OutsideStore) -> Bool {
        let date = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date"), now = PhoneClock.wall
        return WatchTripRules.clockError(date: date, sent: now - tookS, received: now, was: store.clockError)
            .map { store.tell(clockError: $0) } ?? false
    }
}
