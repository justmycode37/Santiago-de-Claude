import Foundation
import WatchConnectivity

/// What the teller needs of the line to the watch. Handed in, so that the tests can look at what is sent.
protocol WatchPost: AnyObject {
    var teller: WatchTeller? { get set }
    /// A watch is paired and has the app.
    var isThere: Bool { get }
    /// Its app is in front, and near: only then does a message arrive.
    var isReachable: Bool { get }
    /// What was sent last with `keep`, also by an earlier start of the app.
    var kept: [String: Any] { get }
    /// The newest in place of the one before; it arrives when the system finds the time for it.
    func keep(_ context: [String: Any]) throws
    func say(_ message: [String: Any])
}

/// An ask from the watch, and when it was sent (by the timetable's clock, which both devices know). `answer`: for one that waits for it.
struct WatchAsked {
    var what: WatchAsk
    var at: Double
    var answer: (([String: Any]) -> Void)?
}

/// The iPhone's end of the line to the watch. It is there from the app's first moment on, for iOS starts the app in the background for a message, also
/// before the first unlock: it reads and writes nothing itself, and what the watch asks waits for the teller, which is made with the stores (`AppParts`).
final class WatchLink: NSObject, WatchPost {
    static let shared = WatchLink()
    /// The watch app is inside this one (docs/watch.md, "Switching it on"). While it is not, there is no line to a watch and no word of one.
    static let isShipped = false

    weak var teller: WatchTeller? {
        didSet {
            teller?.lineChanged()
            let all = waiting
            waiting = []
            for one in all { teller?.take(one) }
        }
    }
    private var waiting: [WatchAsked] = []
    /// (asked for only once it is there: the first look at it takes a moment, and the app's start does not wait for that)
    private var session: WCSession?

    func start() {
        guard WCSession.isSupported() else { return }
        Task.detached(priority: .userInitiated) { [self] in
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    var isThere: Bool {
        session.map { $0.activationState == .activated && $0.isPaired && $0.isWatchAppInstalled } ?? false
    }
    var isReachable: Bool { isThere && session?.isReachable == true }
    var kept: [String: Any] { session?.applicationContext ?? [:] }
    func keep(_ context: [String: Any]) throws {
        try session?.updateApplicationContext(context)
    }
    func say(_ message: [String: Any]) {
        // (one that does not arrive is no loss: the next says more)
        session?.sendMessage(message, replyHandler: nil) { @Sendable _ in }
    }

    private func changed(_ now: WCSession) {
        session = now
        teller?.lineChanged()
    }
    private func hear(_ asked: WatchAsked) {
        if let teller { return teller.take(asked) }
        // (nobody can say anything yet, and the watch is not left waiting for it)
        asked.answer?([:])
        guard asked.what != .news else { return }
        var later = asked
        later.answer = nil
        waiting.append(later)
    }

    /// (the system's answer handler may be called from anywhere, once)
    private nonisolated struct Answer: @unchecked Sendable { var give: (([String: Any]) -> Void)? }
    /// - Parameter sent: when, where it does not say so itself
    private nonisolated func take(
        _ message: [String: Any],
        sent: Double,
        _ answer: (([String: Any]) -> Void)? = nil
    ) {
        guard let what: WatchAsk = WatchParcel.open(message, WatchParcel.ask) else { answer?([:]); return }
        let at = message[WatchParcel.at] as? Double ?? sent, answer = Answer(give: answer)
        WatchParcel.inOrder { self.hear(WatchAsked(what: what, at: at, answer: answer.give)) }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith _: WCSessionActivationState,
                             error _: Error?)
    {
        WatchParcel.inOrder { self.changed(session) }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        WatchParcel.inOrder { self.changed(session) }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        WatchParcel.inOrder { self.changed(session) }
    }
    /// Another watch is worn now.
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        WatchParcel.inOrder { self.changed(session) }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        take(message, sent: Date.now.timeIntervalSince1970)
    }
    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void)
    {
        take(message, sent: Date.now.timeIntervalSince1970, replyHandler)
    }
    /// Sent while the iPhone was away. (One that does not say when may be of any day.)
    nonisolated func session(_: WCSession, didReceiveUserInfo info: [String: Any]) {
        take(info, sent: 0)
    }
}
