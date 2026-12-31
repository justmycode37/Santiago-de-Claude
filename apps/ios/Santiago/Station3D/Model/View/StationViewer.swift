import Foundation
import os

/// The station viewer in Rust (engine/rust/crates/rules/src/architecture/viewer): it lays out the station, its trains and
/// the way, and plays the walk. A question is JSON; the answer is JSON too, with packed numbers after it. Nothing is
/// kept between two questions.
nonisolated enum StationViewer {
    /// What the viewer could not do, and why.
    struct Failure: Error, CustomStringConvertible {
        let command: String, reason: String
        var description: String { "\(command): \(reason)" }
    }
    private struct Wrong: Decodable { let wrong: String }
    static let log = Logger(subsystem: "app.omniroute.santiago", category: "StationViewer")

    /// - Parameter operation: the batch that takes the question; the levels on the map have their own (`LevelRules`)
    static func request<Output: Decodable>(_ name: String, _ input: some Encodable, as _: Output.Type,
                                           operation: UInt32 = 130) throws -> (Output, SceneBatch)
    {
        try request(name, json: JSONEncoder().encode(input), as: Output.self, operation: operation)
    }
    private static func request<Output: Decodable>(_ name: String, json: Data, as _: Output.Type,
                                                   operation: UInt32 = 130) throws -> (Output, SceneBatch)
    {
        let data = Data(#"{"\#(name)":"#.utf8) + json + Data("}".utf8)
        var batch = SceneBatch(operation)
        batch.append(data)
        guard batch.prepare() else { throw Failure(command: name, reason: "no answer") }
        let header = batch.header()
        if let wrong = try? JSONDecoder().decode(Wrong.self, from: header) {
            throw Failure(command: name, reason: wrong.wrong)
        }
        return (try JSONDecoder().decode(Output.self, from: header), batch)
    }
    /// The same where the view goes on without an answer: why there is none is in the log.
    static func answer<Output: Decodable>(_ name: String, _ input: some Encodable,
                                          as _: Output.Type) -> (Output, SceneBatch)?
    {
        logged { try request(name, input, as: Output.self) }
    }
    private static func logged<T>(_ body: () throws -> T) -> T? {
        do { return try body() } catch {
            log.error("\(String(describing: error), privacy: .public)")
            return nil
        }
    }
    /// A question that is encoded already.
    static func ask<Output: Decodable>(_ name: String, json: Data) -> Output? {
        logged { try request(name, json: json, as: Output.self).0 }
    }
    static func ask<Output: Decodable>(_ name: String, _ input: some Encodable) -> Output? {
        answer(name, input, as: Output.self)?.0
    }

    /// A way through the station: east, north, level, height and metres from its start.
    struct Route: Encodable, Sendable {
        struct Step: Encodable, Sendable { let from: Int, to: Int, seconds: Int, kind: String }
        let points: [[Double]], steps: [Step], laid: Bool

        init(_ route: StationRouter.Route?, height z: (Double) -> Double) {
            let route = route.flatMap { $0.same ? nil : $0 }
            points = route.map { zip($0.points, $0.dists).map { p, d in [p.x, p.y, p.level, z(p.level), d] } } ?? []
            steps = route?.steps.map {
                Step(from: $0.from, to: $0.to, seconds: $0.seconds, kind: $0.kind.rawValue)
            } ?? []
            laid = route?.isLaid ?? false
        }
    }
    /// The spot in front of a coach door and inside it.
    struct Door: Encodable, Sendable { let board: Bool, spot: Station3D.XY, inside: Station3D.XY, z: Double }

    struct Group: Decodable, Sendable { let name: String, count: Int }
    private struct Groups: Decodable { let groups: [Group] }

    static func meshes(_ name: String, _ input: some Encodable) -> [String: MeshData] {
        answer(name, input, as: Groups.self).map { meshes($0.0.groups, $0.1) } ?? [:]
    }
    /// A vertex has its place, normal, sRGB colour with alpha, levels, material, texture, cut height and whether it is solid.
    static func meshes(_ groups: [Group], _ bytes: SceneBatch) -> [String: MeshData] {
        var bytes = bytes, result: [String: MeshData] = [:]
        for group in groups {
            let n = group.count, data: [Float] = bytes.array(n * 18)
            var m = MeshData()
            m.indices = Array(0 ..< UInt32(n))
            m.positions.reserveCapacity(n); m.normals.reserveCapacity(n); m.colours.reserveCapacity(n)
            m.extra.reserveCapacity(n); m.uv.reserveCapacity(n)
            for k in stride(from: 0, to: data.count, by: 18) {
                m.positions.append(SIMD3(data[k], data[k + 1], data[k + 2]))
                m.normals.append(SIMD3(data[k + 3], data[k + 4], data[k + 5]))
                m.colours.append(SIMD4(
                    LinearColour.channel(data[k + 6]),
                    LinearColour.channel(data[k + 7]),
                    LinearColour.channel(data[k + 8]),
                    data[k + 9]
                ))
                m.uv.append(SIMD2(data[k + 14], data[k + 15]))
                m.extra.append(SIMD2(data[k + 16], data[k + 17]))
            }
            result[group.name] = m
        }
        return result
    }
}

nonisolated extension Station3D.Model {
    /// The station at the rules with its floors, for what is drawn of it. A published one is open from its files
    /// (`Station3DLoader.station`); one that is made here is opened with the floors it is drawn with.
    func drawn(with floors: Station3D.Solid) throws -> UInt64 {
        if let rules, solid != nil || layout != nil { return rules.id }
        var made = self
        made.solid = floors
        guard let rules = StationRules.open(made) else {
            throw StationViewer.Failure(command: "station", reason: "\(key) cannot be read")
        }
        return rules.id
    }
}
