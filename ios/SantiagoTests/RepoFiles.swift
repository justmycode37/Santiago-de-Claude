// LOGIC_TEST
import Foundation
import XCTest

/// Files of the repository a test reads (the web app's benches, recordings of what it answers): beside this file in the
/// simulator, by the app's resources when `scripts/test-logic.sh` runs the tests on the Mac; not there on a phone.
enum RepoFiles {
    static let root: URL = {
        if let r = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] { return URL(fileURLWithPath: r + "/../../../..").standardizedFileURL }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardizedFileURL
    }()

    static func data(_ path: String) throws -> Data {
        let url = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("\(path) is not here") }
        return try Data(contentsOf: url)
    }

    static func json<T: Decodable>(_ path: String, as: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: data(path)) }
}
