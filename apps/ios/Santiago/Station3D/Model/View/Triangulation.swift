import Foundation

/// Station and level-map polygons, including inner courtyards and wells.
nonisolated enum Triangulation {
    typealias XY = SIMD2<Double>

    static func area(_ r: [XY]) -> Double {
        var s = 0.0
        for k in r.indices { let a = r[k], b = r[(k + 1) % r.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }

    /// Asks the shared station geometry (engine/rust/crates/rules/src/architecture.rs).
    static func ask<Answer: Decodable>(_ question: String, _ input: some Encodable, as _: Answer.Type) -> Answer? {
        Rules.ask(.architecture, [question: input])
    }

    private struct Surface: Decodable {
        let triangles: [Double]
    }

    static func triangles(_ rings: [[XY]]) -> [XY] {
        guard let result = ask("polygon", rings, as: Surface.self) else { return [] }
        let t = result.triangles
        return stride(from: 0, to: t.count, by: 2).map { XY(t[$0], t[$0 + 1]) }
    }
}
