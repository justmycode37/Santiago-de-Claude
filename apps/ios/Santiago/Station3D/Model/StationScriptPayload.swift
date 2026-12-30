import Foundation

/// File IO and decoding of Rust's canonical station records. The same reader
/// handles bundled files, cached downloads and single stations in a layout pack.
nonisolated enum StationScriptPayload {
    enum Failure: Error { case unreadable }

    static func decode<T: Decodable>(_ type: T.Type, from script: Data, key: String? = nil,
                                     kind: StationWire.Format? = nil) throws -> T
    {
        let format: StationWire.Format = kind ?? (type == Station3D.Model.self ? .model :
            type == Station3D.Solid.self ? .solid : .payload)
        guard let text = String(data: script, encoding: .utf8),
              let record: T = StationWire.file(.init(key: key, kind: format, text: text))
        else { throw Failure.unreadable }
        return record
    }
}
