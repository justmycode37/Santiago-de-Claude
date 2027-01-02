import Foundation
import SwiftProtobuf

/// A simulated time (`AppClock`, Settings › Testing tools) goes with every question that depends on the time, as the web's
/// apps/web/src/engine.ts sends it: the engine then answers for that moment. At the real time it goes by its own clock.
nonisolated enum EngineTime {
    /// `message` with the simulated time `t` (unix s) where it asks for no time of its own; as it is when `t` is nil.
    static func at<M: SwiftProtobuf.Message>(_ t: UInt32?, _ message: M) -> M {
        guard let t else { return message }
        func set<R>(_ r: R, _ change: (inout R) -> Void) -> M {
            var r = r
            change(&r)
            return r as! M
        }
        switch message {
        case let r as Kante_V1_DeparturesRequest where !r.hasTime: return set(r) { $0.time = t }
        case let r as Kante_V1_TripRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_VehiclesRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_AroundRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_AboardRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_RefreshRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_DueRequest where !r.hasT: return set(r) { $0.t = t }
        case let r as Kante_V1_PlanRequest where !r.hasTime && r.page.isEmpty: return set(r) { $0.time = t }
        case let r as Kante_V1_WalkRequest where !r.hasTime: return set(r) { $0.time = t }
        default: return message
        }
    }
}
