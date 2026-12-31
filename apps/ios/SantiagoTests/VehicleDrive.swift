// LOGIC_TEST
import CoreLocation
@testable import Santiago

/// One vehicle by itself on a map, moved on by what each answer says of it.
final class VehicleDrive {
    let layout: VehicleLayout
    private let make: VehicleMake
    private var clock = 0.0, last: [MapVehicle] = []

    init(length: Double = 20, bodies: VehicleBodies = VehicleBodies()) {
        layout = VehicleLayout(bodies: bodies)
        make = VehicleMake(parts: [length], width: 2.8, cabs: 2, gap: 0)
    }

    /// Where it is at `t` by an answer, so many seconds after the last time.
    func show(_ hop: VehicleHop, at t: Double, dt: Double) -> VehicleLayout.Mark {
        clock += dt
        let v = MapVehicle(id: "a", hop: hop, make: make, line: ShownLine(category: "", number: ""), headsign: "")
        last = [v]
        layout.step(last, at: t, clock: clock)
        return layout.mark("a")!
    }
    /// How it lies there.
    func placed() -> VehicleLayout.Placed? {
        layout.place(last, clock: clock) { _, _ in .yes }.first
    }
}

extension VehicleHop {
    /// As the map is told of one that is not of the journey under way.
    init(likely v: Kante_V1_Vehicle, t: Double) {
        self.init(v, t: t)
        likely = .init(v)
    }
}
