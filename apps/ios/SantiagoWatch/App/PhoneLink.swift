import Foundation
import WatchConnectivity

/// The line to the iPhone (docs/watch.md, "Between iPhone and watch"). Nothing here waits for it: without the iPhone the watch goes by what it heard last.
final class PhoneLink: NSObject {
    var heard: ((WatchNews) -> Void)?
    var heardTrip: ((WatchTrip?) -> Void)?
    private var session: WCSession? { WCSession.isSupported() ? .default : nil }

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
    /// - Returns: whether the iPhone could be asked at all
    @discardableResult
    func ask(_ what: WatchAsk) -> Bool {
        guard let session, isNear else { return false }
        session.sendMessage(WatchParcel.pack(what, as: WatchParcel.ask)) { @Sendable answer in
            guard let news: WatchNews = WatchParcel.open(answer, WatchParcel.news) else { return }
            Task { @MainActor in self.heard?(news) }
        }
        return true
    }

    /// For later, where it is not near: watchOS hands it over once it is, also when this app no longer runs. (One that still waits is of an earlier trip.)
    func leave(_ what: WatchAsk) {
        guard let session, session.activationState == .activated else { return }
        for t in session.outstandingUserInfoTransfers where t.userInfo[WatchParcel.ask] != nil { t.cancel() }
        var parcel = WatchParcel.pack(what, as: WatchParcel.ask)
        parcel[WatchParcel.at] = Date.now.timeIntervalSince1970
        session.transferUserInfo(parcel)
    }

    private nonisolated func take(_ message: [String: Any]) {
        let news: WatchNews? = WatchParcel.open(message, WatchParcel.news),
            trip: WatchTrip? = WatchParcel.open(message, WatchParcel.trip)
        guard news != nil || trip != nil else { return }
        Task { @MainActor in
            if let news { heard?(news) }
            if let trip { heardTrip?(trip) }
        }
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?)
    {
        take(session.receivedApplicationContext)
        Task { @MainActor in askForNews() }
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
