// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// Files of the repository a test reads (the web app's benches, recordings of what it answers): beside this file, or by the
/// app's resources when `scripts/test-logic.sh` runs the tests.
nonisolated enum RepoFiles {
    static let root: URL = {
        if let r = ProcessInfo.processInfo
            .environment["SANTIAGO_RESOURCES"]
        { return URL(fileURLWithPath: r + "/../../../../..").standardizedFileURL
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..")
            .standardizedFileURL
    }()

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(path))
    }

    static func json<T: Decodable>(_ path: String, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(
            T.self,
            from: data(path)
        )
    }
}
