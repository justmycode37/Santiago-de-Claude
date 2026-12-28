import Foundation
#if os(iOS)
    import os
#endif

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
    /// There is a pause: gives back the memory that only makes the next question a little quicker.
    func rest() -> EngineReply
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

        /// - Parameters:
        ///   - folder: where it keeps what it unpacks of `base`, read from there without taking memory of the app
        ///   - base: the file `base` of the release; without it nil when nothing is kept yet
        init?(folder: URL, release: String, base: Data?) throws {
            var handle: OpaquePointer?
            // (two cores stay for the map)
            let threads = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
            func open(_ data: UnsafePointer<UInt8>?, _ n: Int) -> EngineReply {
                Self.read(kante_open(
                    folder.path(percentEncoded: false),
                    release,
                    data,
                    n,
                    threads,
                    EngineRoom.ways,
                    &handle
                ))
            }
            let said = base.map { Self.bytes($0, open) } ?? open(nil, 0)
            if case .wants = said { return nil }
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
        func rest() -> EngineReply {
            Self.read(kante_rest(handle))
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

/// Whether a phone has the memory for it. Measured: docs/engine.md.
nonisolated enum EngineRoom {
    /// (a phone sold with 4 GB says 3.7)
    static let leastBytes: UInt64 = 3_500_000_000, plentyBytes: UInt64 = 5_300_000_000, freeBytes = 450_000_000
    /// For the timetable (14 MB) and what is unpacked of it (100 MB), with something left.
    static let storageBytes: Int64 = 300_000_000

    static func isIn(_ bytes: UInt64) -> Bool {
        bytes >= leastBytes
    }
    /// How much of the map one question may need, beyond which the server answers it: 0 is as much as the engine finds right.
    static func ways(_ bytes: UInt64) -> Int {
        bytes >= plentyBytes ? 0 : 150_000
    }
    static var ways: Int { ways(ProcessInfo.processInfo.physicalMemory) }
    /// What iOS leaves this app now is enough for a large question. (0: it does not say, as in the simulator.)
    static var isFree: Bool {
        #if os(iOS)
            let left = os_proc_available_memory()
            return left == 0 || left >= freeBytes
        #else
            return true
        #endif
    }
}

extension LocalEngine {
    /// The engine in the app, with the files of `server`; nil where it is not to run: on a phone with little memory, in the tests, and with `-santiago.engine server`.
    nonisolated static func own(of server: URL) -> LocalEngine? {
        #if canImport(KanteEngine)
            #if DEBUG
                guard NSClassFromString("XCTestCase") == nil else { return nil }
            #endif
            guard UserDefaults.standard.string(forKey: "santiago.engine") != "server" else { return nil }
            guard EngineRoom.isIn(ProcessInfo.processInfo.physicalMemory) else { return nil }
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
                open: { try EngineLibrary(folder: $0, release: $1, base: $2) },
                get: { r in
                    let (data, response) = try await session.data(for: r, upTo: 64 << 20)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    return (data, http)
                },
                hasRoom: { EngineRoom.isFree },
                hasStorage: {
                    let free = try? URL.cachesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                        .volumeAvailableCapacity
                    return Int64(free ?? .max) >= EngineRoom.storageBytes
                }
            ))
        #else
            return nil
        #endif
    }
}
