// LOGIC_TEST
import Foundation
@testable import Santiago

/// The shared rules (`Rules`) for tests that run without the engine's library, by scripts/test-logic.sh: the same Rust code answers through a pipe, a question a
/// line in and an answer a line out (`cargo build -p kante-rules --example door`). With the library, as in the simulator, there is nothing to open.
nonisolated enum RulesDoor {
    struct Missing: Error, CustomStringConvertible { var description: String }

    /// Throws where nothing can answer: a test that needs the rules fails then, it is not left out.
    static func open() throws {
        #if os(macOS) || os(Linux)
            _ = try Rules.testPipe.get()
        #else
            guard Rules.isThere else { throw Missing(description: "built without the engine's library") }
        #endif
    }

}
