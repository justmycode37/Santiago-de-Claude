import UIKit

/// Lets go of what the 3D stations keep in memory: at once when memory is short, and when the app has been out of sight for a
/// while. The station on screen stays, all else is read or worked out again when it is asked for.
@MainActor final class StationMemory {
    static let shared = StationMemory()

    /// The station on screen: an engine id, UIC number, key or name.
    var shown: String?
    /// How long out of sight is a while. (An app that is not followed on a journey is put to sleep some 30 seconds after it
    /// left the screen, and does nothing from then on.)
    private let away: Duration
    private let release: (_ keeping: String?) async -> Void
    private var watchers: [NSObjectProtocol] = []
    private var leaving: Task<Void, Never>?

    init(
        away: Duration = .seconds(20),
        release: @escaping (_ keeping: String?) async -> Void = { await StationMemory.letGo(keeping: $0) }
    ) {
        self.away = away; self.release = release
        watch(UIApplication.didReceiveMemoryWarningNotification) { m in Task { await m.release(m.shown) } }
        watch(UIApplication.didEnterBackgroundNotification) { $0.left() }
        watch(UIApplication.willEnterForegroundNotification) { $0.leaving?.cancel() }
    }
    isolated deinit {
        watchers.forEach(NotificationCenter.default.removeObserver)
        leaving?.cancel()
    }
    private func watch(_ name: Notification.Name, _ act: @escaping @MainActor (StationMemory) -> Void) {
        watchers
            .append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
    }

    private func left() {
        leaving?.cancel()
        let awake = Awake()
        leaving = Task { [away, release, shown] in
            try? await Task.sleep(for: away)
            if !Task.isCancelled { await release(shown) }
            awake.end()
        }
        // (the system wants to put the app to sleep sooner: all stays as it is)
        awake.begin { [weak self] in self?.leaving?.cancel() }
    }

    /// Keeps the app from being put to sleep until its end.
    private final class Awake {
        private var id = UIBackgroundTaskIdentifier.invalid
        func begin(_ expired: @escaping @MainActor () -> Void) {
            id = UIApplication.shared.beginBackgroundTask(withName: "Stations in memory") {
                MainActor.assumeIsolated { expired(); self.end() }
            }
        }
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    @concurrent static func letGo(keeping station: String?) async {
        let key = station.flatMap { Station3DCatalog.viewKey(for: $0) }
        await Station3DLoader.shared.letGo(keeping: key)
        StationRouter.letGo(keeping: key)
        await StationWalks.shared.letGo()
        await TrainFormationStore.shared.letGo()
    }
}
