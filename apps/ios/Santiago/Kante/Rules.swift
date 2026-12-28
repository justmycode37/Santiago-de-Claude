import Foundation
#if canImport(KanteEngine)
    import KanteEngine
#endif

/// The small rules that are written once in Rust for all apps (engine/rust/crates/rules/README.md), answered on this phone, at once and on any thread, by the
/// engine's library: without its files, and also while the engine is closed.
nonisolated enum Rules {
    /// What the rules of `crate` answer; nil for "nothing", and where the app was built without the library.
    static func ask<Answer: Decodable>(_ crate: String, _ question: some Encodable,
                                       as _: Answer.Type = Answer.self) -> Answer?
    {
        guard let text = try? JSONEncoder().encode([crate: question]), let said = door(text) else { return nil }
        do {
            let answer = try JSONDecoder().decode(Said<Answer>.self, from: said)
            assert(answer.wrong == nil, answer.wrong ?? "")
            return answer.is
        } catch {
            assertionFailure("\(crate): \(error)")
            return nil
        }
    }

    /// What a journey says with the times this phone knows better itself, by the engine's own rules (engine/rust/crates/answer/src/said.rs, `by_own`); nil where
    /// nothing can be said, and where the app was built without the library.
    static func said(_ journey: Kante_V1_HeldJourney, by trips: [Kante_V1_Trip]) -> Kante_V1_JourneySaid? {
        guard let journey = try? journey.serializedData(),
              let trips = try? Kante_V1_RefreshResponse.with({ $0.trips = trips }).serializedData(),
              let said = own(journey, trips) else { return nil }
        return try? Kante_V1_JourneySaid(serializedBytes: said)
    }

    private struct Said<Answer: Decodable>: Decodable { var `is`: Answer?, wrong: String? }

    #if canImport(KanteEngine)
        static let isThere = true
        private static func door(_ question: Data) -> Data? {
            let t = question.withUnsafeBytes { kante_rules($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            defer { kante_task_free(t) }
            return Int(t.kind) == KANTE_SAID ? t.data.map { Data(bytes: $0, count: t.len) } : nil
        }
        private static func own(_ journey: Data, _ trips: Data) -> Data? {
            let t = journey.withUnsafeBytes { j in
                trips.withUnsafeBytes { t in
                    kante_said(
                        j.bindMemory(to: UInt8.self).baseAddress,
                        j.count,
                        t.bindMemory(to: UInt8.self).baseAddress,
                        t.count
                    )
                }
            }
            defer { kante_task_free(t) }
            return Int(t.kind) == KANTE_SAID ? t.data.map { Data(bytes: $0, count: t.len) } : nil
        }
    #else // (the logic's tests on the Mac go without)
        static let isThere = false
        /// (the tests put the same rules here: SantiagoTests/RulesDoor.swift; `isShut`: as without them, for one test alone while others run beside it)
        nonisolated(unsafe) static var opened: (Data) -> Data? = { _ in nil }
        @TaskLocal static var isShut = false
        private static func door(_ question: Data) -> Data? {
            isShut ? nil : opened(question)
        }
        /// (SantiagoTests/SaidStandIn.swift)
        nonisolated(unsafe) static var openedSaid: (Data, Data) -> Data? = { _, _ in nil }
        private static func own(_ journey: Data, _ trips: Data) -> Data? {
            openedSaid(journey, trips)
        }
    #endif
}
