import Network
import Observation

/// Whether the device has a network, for what a search says without one and for searching again once it is back.
@Observable
final class ConnectionWatch {
    private(set) var isOnline = true
    /// Low Data Mode: only what one has asked for, no photos.
    private(set) var isConstrained = false
    /// Told each time the network is back.
    @ObservationIgnored var cameBack: () -> Void = {}
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status != .unsatisfied, constrained = path.isConstrained
            Task { @MainActor in if let self, !self.isTold { self.changed(online, constrained) } }
        }
        monitor.start(queue: DispatchQueue(label: "santiago.connection"))
    }

    @ObservationIgnored private var isTold = false
    /// From now on the system is not listened to: a test says it in its place (`changed`).
    func stopListening() {
        isTold = true
        monitor.cancel()
    }

    /// What the system says of it.
    func changed(_ online: Bool, _ constrained: Bool) {
        if isConstrained != constrained { isConstrained = constrained }
        let was = isOnline
        if was != online { isOnline = online }
        if online, !was { cameBack() }
    }

    deinit { monitor.cancel() }
}
