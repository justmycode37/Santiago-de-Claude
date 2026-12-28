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
            try opened.get()
        #else
            guard Rules.isThere else { throw Missing(description: "built without the engine's library") }
        #endif
    }

    #if os(macOS) || os(Linux)
        private static let opened = Result {
            guard let path = ProcessInfo.processInfo.environment["SANTIAGO_RULES_DOOR"],
                  FileManager.default.isExecutableFile(atPath: path)
            else {
                throw Missing(description: "The camera's rules are Rust, and their program is not there (SANTIAGO_RULES_DOOR): "
                    + "scripts/test-logic.sh builds it with cargo (https://rustup.rs)")
            }
            let pipe = try Pipe(path)
            Rules.opened = pipe.ask
        }

        /// (the program ends when its input does: with the tests)
        private final class Pipe: @unchecked Sendable {
            private let lock = NSLock(), program = Process(), questions = Foundation.Pipe(), answers = Foundation.Pipe()
            private var read = Data()

            init(_ path: String) throws {
                program.executableURL = URL(fileURLWithPath: path)
                (program.standardInput, program.standardOutput) = (questions, answers)
                signal(SIGPIPE, SIG_IGN) // (a program that is gone is a failed test, not the end of all of them)
                try program.run()
            }

            func ask(_ question: Data) -> Data? {
                lock.withLock {
                    guard (try? questions.fileHandleForWriting.write(contentsOf: question + [10])) != nil
                    else { return nil }
                    while true {
                        if let end = read.firstIndex(of: 10) {
                            defer { read = Data(read[(end + 1)...]) }
                            return Data(read[..<end])
                        }
                        let more = answers.fileHandleForReading.availableData
                        if more.isEmpty { return nil }
                        read += more
                    }
                }
            }
        }
    #endif
}
