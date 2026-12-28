// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// Files of the repository a test reads (the web app's benches, recordings of what it answers): beside this file in the
/// simulator, by the app's resources when `scripts/test-logic.sh` runs the tests on the Mac; not there on a phone.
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
        let url = root.appendingPathComponent(path)
        #if targetEnvironment(simulator) || os(macOS)
            return try Data(contentsOf: url) // (they belong there: a missing one is a failure, not a test left out)
        #else
            guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("\(path) is not on the phone") }
            return try Data(contentsOf: url)
        #endif
    }

    static func json<T: Decodable>(_ path: String, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(
            T.self,
            from: data(path)
        )
    }
}

nonisolated extension BridgeFile {
    /// All of Switzerland, read once for all tests: it takes seconds without the compiler's optimisation.
    static let whole = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/bridges.bin"))
        .flatMap { BridgeFile($0) }
}
