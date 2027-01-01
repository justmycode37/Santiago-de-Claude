import Foundation
#if os(iOS)
    import KanteEngine
#endif

/// The small rules that are written once in Rust for all apps (engine/rust/crates/rules/README.md), answered on this phone, at once and on any thread, by the
/// engine's library: without its files, and also while the engine is closed.
nonisolated enum Rules {
    /// What the rules of `crate` answer; nil for an absent result or a failed request.
    static func ask<Answer: Decodable>(_ crate: RuleName, _ question: some Encodable,
                                       as _: Answer.Type = Answer.self) -> Answer?
    {
        let encoder = JSONEncoder()
        // (the rules refuse it as what it is no number, and know then that something was lost)
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf",
                                                                      nan: "nan")
        guard let text = try? encoder.encode([crate.rawValue: question]),
              let said = door(text) else { return nil }
        guard let answer = try? JSONDecoder().decode(Said<Answer>.self, from: said),
              answer.wrong == nil else { return nil }
        return answer.is
    }

    #if !SANTIAGO_SHARE && !SANTIAGO_WIDGETS
        /// What a journey says with the times this phone knows better itself, by the engine's own rules (engine/rust/crates/answer/src/said.rs, `by_own`); nil when the journey has no matching trips.
        static func said(_ journey: Kante_V1_HeldJourney, by trips: [Kante_V1_Trip]) -> Kante_V1_JourneySaid? {
            guard let journey = try? journey.serializedData(),
                  let trips = try? Kante_V1_RefreshResponse.with({ $0.trips = trips }).serializedData(),
                  let said = own(journey, trips) else { return nil }
            return try? Kante_V1_JourneySaid(serializedBytes: said)
        }
    #endif

    private struct Said<Answer: Decodable>: Decodable { var `is`: Answer?, wrong: String? }

    #if os(iOS)
        static let isThere = true
        fileprivate static func door(_ question: Data) -> Data? {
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
        /// The same rules, in a library of the tests' own (SantiagoTests/RulesDoor.swift; engine/rust/crates/rules/examples/library.rs).
        static let testLibrary = Result { () throws -> Library in
            guard let path = ProcessInfo.processInfo.environment["SANTIAGO_RULES"],
                  let library = Library(path) else { throw CocoaError(.fileNoSuchFile) }
            return library
        }

        struct Library: Sendable {
            private typealias Answer = @convention(c) (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int>)
                -> UnsafeMutablePointer<UInt8>?
            private typealias Free = @convention(c) (UnsafeMutablePointer<UInt8>, Int) -> Void
            private let answer: Answer, free: Free

            init?(_ path: String) {
                guard let library = dlopen(path, RTLD_NOW), let answer = dlsym(library, "rules_answer"),
                      let free = dlsym(library, "rules_free") else { return nil }
                self.answer = unsafeBitCast(answer, to: Answer.self)
                self.free = unsafeBitCast(free, to: Free.self)
            }
            func ask(_ question: Data) -> Data? {
                var n = 0
                guard let said = question.withUnsafeBytes({ answer(
                    $0.bindMemory(to: UInt8.self).baseAddress,
                    $0.count,
                    &n
                ) })
                else { return nil }
                defer { free(said, n) }
                return Data(bytes: said, count: n)
            }
        }
        /// (`isShut`: as without them, for one test alone while others run beside it)
        @TaskLocal static var isShut = false
        fileprivate static func door(_ question: Data) -> Data? {
            isShut ? nil : (try? testLibrary.get())?.ask(question)
        }
        /// (SantiagoTests/SaidStandIn.swift)
        nonisolated(unsafe) static var openedSaid: (Data, Data) -> Data? = { _, _ in nil }
        private static func own(_ journey: Data, _ trips: Data) -> Data? {
            openedSaid(journey, trips)
        }
    #endif
}
