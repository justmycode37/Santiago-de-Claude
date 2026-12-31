import CoreLocation
import simd

/// How high the rails lie in a tunnel, for trains and for the journey's line. Where the tunnels are, which hang together and
/// how deep they go is the shared rules' (engine/rust/crates/tunnel): what this app adds is the height of the way before
/// each portal, as the world draws it.
nonisolated struct TunnelHeights: Sendable {
    private struct Name: Hashable { var mode: Kante_V1_Mode, tunnel: UInt32 }
    /// By tunnel: the heights before its portals; empty while one of them is not known.
    private var known: [Name: (version: Int, portals: [Double])] = [:]

    /// Metres above the sea; nil outside of a tunnel, and while the land before one of its portals is not known.
    /// - Parameters:
    ///   - version: the portals' heights are remembered for as long as it stays the same (`MapWorld.landVersion`)
    ///   - ground: the land over it, where that is known
    ///   - way: the height of the rails outside of a tunnel, on a bridge too, and where they go there, east and north (`WorldContext.way`)
    mutating func height(
        at c: CLLocationCoordinate2D,
        _ mode: Kante_V1_Mode,
        version: Int,
        ground: Double?,
        way: (CLLocationCoordinate2D, SIMD2<Double>) -> Double?
    ) -> Double? {
        let at = VehicleBodies.point(c)
        guard let mouths = TunnelsWire.portals(.init(at: at, mode: mode.rawValue)) else { return nil }
        let name = Name(mode: mode, tunnel: mouths.tunnel)
        if known[name]?.version != version {
            let all = mouths.portals.compactMap { p in
                way(VehicleBodies.coordinate(p.at), SIMD2(p.toward[0], p.toward[1]))
            }
            known[name] = (version, all.count == mouths.portals.count ? all : [])
        }
        guard let portals = known[name]?.portals, !portals.isEmpty else { return nil }
        return TunnelsWire.height(.init(
            at: at,
            ground: ground,
            mode: mode.rawValue,
            open: TunnelMouth.inside,
            portals: portals
        ))
    }

    /// Whether what lies from each of the one places to the other of its number is along a tunnel.
    static func along(
        from: [CLLocationCoordinate2D],
        to: [CLLocationCoordinate2D],
        _ mode: Kante_V1_Mode
    ) -> [Bool] {
        TunnelsWire.along(.init(
            from: from.map(VehicleBodies.point),
            mode: mode.rawValue,
            to: to.map(VehicleBodies.point)
        )) ?? from.map { _ in false }
    }
}
