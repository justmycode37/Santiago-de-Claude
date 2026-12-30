import Foundation

/// File IO and decoding of Rust's canonical station records. The same reader
/// handles bundled files, cached downloads and single stations in a layout pack.
nonisolated enum StationScriptPayload {
    enum Failure: Error { case unreadable }

    static func payload(of script: Data, key: String? = nil, kind: StationWire.Format = .payload) throws -> Data {
        guard let text = String(data: script, encoding: .utf8),
              let json = StationWire.file(.init(key: key, kind: kind, text: text)) else { throw Failure.unreadable }
        return Data(json.utf8)
    }

    static func decode<T: Decodable>(_ type: T.Type, from script: Data, key: String? = nil,
                                     kind: StationWire.Format? = nil) throws -> T
    {
        let format: StationWire.Format = kind ?? (type == Station3D.Model.self ? .model :
            type == Station3D.Solid.self ? .solid : .payload)
        return try JSONDecoder().decode(type, from: payload(of: script, key: key, kind: format))
    }
}
