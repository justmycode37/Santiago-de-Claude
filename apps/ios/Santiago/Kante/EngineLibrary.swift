import Foundation

/// The team's engine as it runs in the app: the server's own answering code (engine/rust/crates/client) over those parts of the timetable and the map
/// that a question needs. Used by one at a time (`LocalEngine`).
nonisolated protocol EngineCore: AnyObject {
    func ask(_ method: String, _ request: Data) -> EngineReply
    /// A file that was missing; nil: there is none.
    func add(_ name: String, _ data: Data?) -> EngineReply
    /// The server's live data and its clock; nil: from here on the timetable alone.
    func live(_ data: Data?, now: Double?) -> EngineReply
    /// A question that wanted files is not asked again.
    func giveUp()
}

nonisolated enum EngineReply: Equatable {
    /// The message of the answer.
    case done(Data)
    /// These files are missing: `add` them and ask again.
    case wants([String])
    /// The gRPC status and what is said of it.
    case refused(Int, String)
    case failed(String)
    /// It is not to be used any more.
    case broken
}

#if canImport(KanteEngine) // (the logic's tests on the Mac go without)
    import KanteEngine

    nonisolated final class EngineLibrary: EngineCore {
        static var format: Int { Int(kante_format()) }
        private let handle: OpaquePointer

        /// - Parameter base: the file `base` of a release
        init(base: Data) throws {
            var handle: OpaquePointer?
            // (two cores stay for the map)
            let threads = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
            let said = Self.bytes(base) { Self.read(kante_new($0, $1, threads, &handle)) }
            guard let handle else { throw LocalEngine.Failure(said) }
            self.handle = handle
        }
        deinit { kante_free(handle) }

        func ask(_ method: String, _ request: Data) -> EngineReply {
            Self.bytes(request) { Self.read(kante_ask(
                handle,
                method,
                $0,
                $1
            )) }
        }
        func add(_ name: String, _ data: Data?) -> EngineReply {
            data.map { Self.bytes($0) { Self.read(kante_add(
                handle,
                name,
                $0,
                $1
            )) } } ?? Self.read(kante_add(handle, name, nil, 0))
        }
        func live(_ data: Data?, now: Double?) -> EngineReply {
            let now = Int64(now ?? 0)
            return data.map { Self.bytes($0) { Self.read(kante_live(handle, $0, $1, now)) } } ?? Self.read(kante_live(
                handle,
                nil,
                0,
                now
            ))
        }
        func giveUp() {
            kante_give_up(handle)
        }

        /// (never a null pointer: that says that there is no file)
        private static func bytes<T>(_ data: Data, _ body: (UnsafePointer<UInt8>, Int) -> T) -> T {
            data.withUnsafeBytes { b in
                guard let start = b.bindMemory(to: UInt8.self).baseAddress else { var none: UInt8 = 0; return body(
                    &none,
                    0
                ) }
                return body(start, b.count)
            }
        }
        private static func read(_ r: KanteReply) -> EngineReply {
            defer { kante_reply_free(r) }
            let data = Data(bytes: r.data, count: r.len)
            func text() -> String {
                String(decoding: data, as: UTF8.self)
            }
            return switch Int(r.kind) {
            case KANTE_DONE: .done(data)
            case KANTE_WANTS: .wants(text().split(separator: "\n").map(String.init))
            case KANTE_REFUSED: .refused(Int(r.code), text())
            case KANTE_FAILED: .failed(text())
            default: .broken
            }
        }
    }
#endif

extension LocalEngine {
    /// The engine in the app, with the files of `server`; nil where it is not to run: in the tests, and with `-santiago.engine server`.
    nonisolated static func own(of server: URL) -> LocalEngine? {
        #if canImport(KanteEngine)
            #if DEBUG
                guard NSClassFromString("XCTestCase") == nil else { return nil }
            #endif
            guard UserDefaults.standard.string(forKey: "santiago.engine") != "server" else { return nil }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil // (it keeps its files itself)
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.waitsForConnectivity = false
            config.timeoutIntervalForResource = 180 // (what only trickles ends)
            config.allowsConstrainedNetworkAccess = false // (in Low Data Mode the server does it all)
            let session = URLSession(configuration: config)
            return LocalEngine(.init(
                server: server,
                folder: URL.cachesDirectory.appending(path: "Kante"),
                format: EngineLibrary.format,
                open: { try EngineLibrary(base: $0) },
                get: { r in
                    let (data, response) = try await session.data(for: r, upTo: 64 << 20)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    return (data, http)
                }
            ))
        #else
            return nil
        #endif
    }
}
