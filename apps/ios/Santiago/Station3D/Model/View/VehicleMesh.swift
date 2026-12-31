import Foundation

nonisolated enum VehicleMesh {
    struct Mark: Hashable, Sendable, Decodable {
        let kind: String, x0: Float, x1: Float, h0: Float, h1: Float
    }
    typealias Skin = [Mark]
    struct Car: Decodable { let name: String, on: Bool, marks: Skin }
    struct Result: Decodable {
        let groups: [StationViewer.Group], skins: [Car], foot: Float
    }
    private struct Input: Encodable {
        struct Coach: Encodable {
            let a: Station3D.XY, b: Station3D.XY, idx: Int, noseA: Bool, noseB: Bool, coach: TrainCoach?
        }
        let kind: String, narrow: Bool, floor: Double, depth: Double, stretch: Double, centre: Station3D.XY
        let side: Station3D.XY, targets: Set<Int>, heading: Double?, cars: [Coach]
    }

    static func make(_ vehicle: StationVehicle, in plan: StationPlan) -> (Result, [String: MeshData])? {
        let l = vehicle.layout
        let input = Input(kind: l.kind.rawValue, narrow: l.narrow, floor: plan.z(l.level),
                          depth: plan.solid.bedDepth(l.level), stretch: plan.stretch, centre: plan.centre,
                          side: l.side, targets: vehicle.targets, heading: vehicle.heading, cars: l.cars.map {
                              .init(a: $0.a, b: $0.b, idx: $0.idx, noseA: $0.noseA, noseB: $0.noseB, coach: $0.coach)
                          })
        guard let (answer, bytes) = StationViewer.answer("train", input, as: Result.self) else { return nil }
        return (answer, StationViewer.meshes(answer.groups, bytes))
    }
}
