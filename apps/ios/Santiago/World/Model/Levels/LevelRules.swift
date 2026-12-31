import Foundation

/// The levels of a station on the map in Rust (engine/rust/crates/rules/src/architecture/levels): what is drawn of them, and which of them is shown. Asked as the station viewer is.
nonisolated enum LevelRules {
    static func request<Output: Decodable>(_ name: String, _ input: some Encodable,
                                           as _: Output.Type) throws -> (Output, SceneBatch)
    {
        try StationViewer.request(name, input, as: Output.self, operation: 131)
    }
    /// What goes on without an answer: why there is none is in the log.
    static func ask<Output: Decodable>(_ name: String, _ input: some Encodable) -> Output? {
        do { return try request(name, input, as: Output.self).0 } catch {
            StationViewer.log.error("\(String(describing: error), privacy: .public)")
            return nil
        }
    }
    /// The same where there may be nothing to answer.
    static func find<Output: Decodable>(_ name: String, _ input: some Encodable) -> Output? {
        let said: Output?? = ask(name, input)
        return said ?? nil
    }
}
