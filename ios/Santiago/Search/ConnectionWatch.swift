import Network
import Observation

/// Whether the device has a network, for what a search says without one and for searching again once it is back.
@Observable
final class ConnectionWatch {
    private(set) var isOnline = true
    /// Told each time the network is back.
    @ObservationIgnored var cameBack: () -> Void = {}
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status != .unsatisfied
            Task { @MainActor in self?.changed(online) }
        }
        monitor.start(queue: DispatchQueue(label: "santiago.connection"))
    }

    private func changed(_ online: Bool) {
        let was = isOnline
        if was != online { isOnline = online }
        if online, !was { cameBack() }
    }

    deinit { monitor.cancel() }
}
