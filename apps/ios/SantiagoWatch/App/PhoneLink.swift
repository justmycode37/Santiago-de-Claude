import Foundation
import WatchConnectivity

/// The line to the iPhone (docs/watch.md, "Between iPhone and watch"). Nothing here waits for it: without the iPhone the watch goes by what it heard last.
final class PhoneLink: NSObject {
    /// What has come, in the order it came. `asked`: what `mark` was when the watch asked for it.
    var heard: ((_ news: WatchNews, _ asked: Int?) -> Void)?
    var heardTrip: ((WatchTripWord) -> Void)?
    /// How much has been heard up to now (`WatchHeard.count`).
    var mark: (() -> Int)?
    /// The iPhone can be asked again.
    var isBack: (() -> Void)?
    private var session: WCSession? { WCSession.isSupported() ? .default : nil }
    private let store: OutsideStore

    init(store: OutsideStore) {
        self.store = store
        super.init()
    }
    /// The timetable's time: the only clock both devices know.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }

    func start() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    var isNear: Bool { session.map { $0.activationState == .activated && $0.isReachable } ?? false }

    /// Everything anew, where the iPhone is near.
    func askForNews() {
        ask(.news)
    }
    /// - Parameter at: when it was asked for, by the timetable's clock; nil: now
    /// - Returns: whether the iPhone could be asked at all
    @discardableResult
    func ask(_ what: WatchAsk, at: Double? = nil) -> Bool {
        guard let session, isNear else { return false }
        let asked = mark?(), at = at ?? time
        session.sendMessage(Self.parcel(what, at), replyHandler: { @Sendable answer in
            self.take(answer, asked: asked)
        }, errorHandler: { @Sendable _ in
            // (it went away in that moment: it is told later. For news it is asked again.)
            if what != .news { WatchParcel.inOrder { self.leave(what, at: at) } }
        })
        return true
    }

    /// For later, where it is not near: watchOS hands it over once it is, also when this app no longer runs. (One of the same kind that still waits is of an earlier trip.)
    func leave(_ what: WatchAsk, at: Double? = nil) {
        guard let session, session.activationState == .activated else { return }
        for t in session.outstandingUserInfoTransfers {
            let waiting: WatchAsk? = WatchParcel.open(t.userInfo, WatchParcel.ask)
            if waiting?.isSameKind(as: what) == true { t.cancel() }
        }
        session.transferUserInfo(Self.parcel(what, at ?? time))
    }
    private static func parcel(_ what: WatchAsk, _ at: Double) -> [String: Any] {
        WatchParcel.pack(what, as: WatchParcel.ask).merging([WatchParcel.at: at]) { $1 }
    }

    /// watchOS has woken the app for what the iPhone sent, and puts it to sleep again after this: all of it is taken by then.
    func settle() async {
        for _ in 0 ..< 50 {
            if let session, session.activationState == .activated, !session.hasContentPending { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        await withCheckedContinuation { done in WatchParcel.inOrder { done.resume() } }
    }

    private nonisolated func take(_ message: [String: Any], asked: Int? = nil) {
        let news: WatchNews? = WatchParcel.open(message, WatchParcel.news),
            word: WatchTripWord? = WatchParcel.open(message, WatchParcel.trip)
        guard news != nil || word != nil else { return }
        WatchParcel.inOrder {
            if let news { self.heard?(news, asked) }
            if let word { self.heardTrip?(word) }
        }
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?)
    {
        guard state == .activated else { return }
        take(session.receivedApplicationContext)
        WatchParcel.inOrder { self.askForNews() }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { WatchParcel.inOrder { self.isBack?() } }
    }
    nonisolated func session(_: WCSession, didReceiveApplicationContext context: [String: Any]) {
        take(context)
    }
    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        take(message)
    }
    nonisolated func session(_: WCSession, didReceiveUserInfo info: [String: Any]) {
        take(info)
    }
}
