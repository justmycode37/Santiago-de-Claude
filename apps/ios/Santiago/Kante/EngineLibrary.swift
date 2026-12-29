import Foundation
#if os(iOS)
    import os
#endif

/// The team's engine as it runs in the app: the server's own answering code over those parts of the timetable and the map that a question needs, with all
/// that goes on round it (engine/rust/crates/client). It is told what happened, and says what is to be done (`next`). Used by one at a time
/// (`LocalEngine`). `now`: in ms, on a clock that goes on while the phone sleeps.
nonisolated protocol EngineSession: AnyObject {
    func front(_ on: Bool, _ now: Int64)
    func again(online: Bool, _ now: Int64)
    func memoryIsShort(_ now: Int64)
    func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64)
    func prepare(_ request: Data, wakes: Bool, _ now: Int64)
    func cancel(_ id: UInt64, _ now: Int64)
    func room(memory: Bool, storage: Bool)
    func got(_ id: UInt64, _ file: EngineFile, _ now: Int64)
    /// May take a second.
    func next(_ now: Int64) -> EngineTask
}

/// What came of a file asked of the server: its status (0: no answer), the server's clock then (unix s, 0: not said), and when it began to come (nil: just now).
nonisolated struct EngineFile: Sendable {
    var code: Int, data: Data, etag = "", date: Int64 = 0
    var came: Int64?
    /// As `code`: it came, but could not be kept.
    static let notKept = 507
    /// It was not asked for: the phone is in Low Data Mode.
    var isHeldBack = false
}

/// What the app is to do (KanteEngine/include/kante_engine.h).
nonisolated enum EngineTask {
    /// Nothing, until something happens or it is so late (-1: no such time).
    case wait(till: Int64)
    case more
    case get(UInt64, path: String, etag: String, pauseS: Double, diskOnly: Bool = false)
    case drop(String), note(Data), room
    case said(UInt64, LocalEngine.Answer)
    case state(LocalEngine.State)
    /// How the ways for few stairs and none stand, each time that it changes.
    case ways(LocalEngine.Ways)
    case tidy(String), log(String)
    /// After a mistake in it: it does nothing any more.
    case ended
}

#if canImport(KanteEngine) // (the logic's tests on the Mac go without)
    import KanteEngine

    nonisolated final class EngineLibrary: EngineSession {
        private let handle: OpaquePointer

        /// - Parameters:
        ///   - folder: where it keeps what it unpacks of the timetable, read from there without taking memory of the app
        ///   - noted: what `.note` said another time
        init(folder: URL, noted: Data?, _ now: Int64) {
            // (two cores stay for the map)
            let threads = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
            let ways = EngineRoom.ways(ProcessInfo.processInfo.physicalMemory)
            handle = Self.bytes(noted ?? Data()) {
                kante_session_new(folder.path(percentEncoded: false), $0, $1, threads, ways, now)
            }
        }
        deinit { kante_session_free(handle) }

        func front(_ on: Bool, _ now: Int64) {
            kante_session_front(handle, on, now)
        }
        func again(online: Bool, _ now: Int64) {
            kante_session_again(handle, online, now)
        }
        func memoryIsShort(_ now: Int64) {
            kante_session_memory_is_short(handle, now)
        }
        func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64) {
            Self.bytes(request) { kante_session_ask(handle, id, method, $0, $1, alone, now) }
        }
        func prepare(_ request: Data, wakes: Bool, _ now: Int64) {
            Self.bytes(request) { kante_session_prepare(handle, $0, $1, wakes, now) }
        }
        func cancel(_ id: UInt64, _ now: Int64) {
            kante_session_cancel(handle, id, now)
        }
        func room(memory: Bool, storage: Bool) {
            kante_session_room(handle, memory, storage)
        }
        func got(_ id: UInt64, _ file: EngineFile, _ now: Int64) {
            Self.bytes(file.data) {
                kante_session_got(
                    handle,
                    id,
                    UInt32(file.code),
                    $0,
                    $1,
                    file.etag,
                    file.date,
                    file.came ?? now,
                    now
                )
            }
        }

        func next(_ now: Int64) -> EngineTask {
            let t = kante_session_next(handle, now)
            defer { kante_task_free(t) }
            let data = t.data.map { Data(bytes: $0, count: t.len) } ?? Data()
            var text: String { String(decoding: data, as: UTF8.self) }
            switch Int(t.kind) {
            case KANTE_WAIT: return .wait(till: t.ms)
            case KANTE_MORE: return .more
            case KANTE_GET:
                let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
                return .get(t.id, path: String(parts[0]), etag: String(parts.last!), pauseS: Double(t.ms) / 1000,
                            diskOnly: t.code == 1)
            case KANTE_DROP: return .drop(text)
            case KANTE_NOTE: return .note(data)
            case KANTE_ROOM: return .room
            // (`code` 0 and 2, there is no live data or it was too slow: either way it is looked for again with the next question)
            case KANTE_SAID: return .said(t.id, .done(data, isLive: t.code == 1))
            case KANTE_SAID_NO: return .said(t.id, .refused(Int(t.code), text))
            case KANTE_NOT_NOW:
                switch t.code {
                case 1: return .said(t.id, .notYet)
                case 2: return .said(t.id, .noWays(.loading))
                case 3: return .said(t.id, .noWays(.held))
                default: return .said(t.id, .none)
                }
            case KANTE_SERVERS: return .said(t.id, .servers)
            case KANTE_STATE: return .state(LocalEngine.State(rawValue: Int(t.code)) ?? .closed)
            case KANTE_TIDY: return .tidy(text)
            case KANTE_LOG: return .log(text)
            case KANTE_PATHS:
                return LocalEngine.Ways(rawValue: Int(t.code))
                    .map { EngineTask.ways($0) } ?? .log("Unknown: ways \(t.code)")
            case KANTE_ENDED: return .ended
            // (of a newer engine: nothing that this app has to do)
            default: return .log("Unknown: kind \(t.kind)")
            }
        }

        private static func bytes<T>(_ data: Data, _ body: (UnsafePointer<UInt8>?, Int) -> T) -> T {
            data.withUnsafeBytes { body($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }
    }
#elseif os(iOS)
    #if DEBUG
        #warning(
            "Missing KanteEngine. No on-device planning, prices or camera recognition. Run apps/ios/scripts/build-engine.sh."
        )
    #else
        #error("Release requires KanteEngine for this destination. Run apps/ios/scripts/build-engine.sh.")
    #endif
#endif

/// Whether a phone has room for it now. Every iPhone may open it. Measured: docs/engine.md.
nonisolated enum EngineRoom {
    /// To open it. (It is asked nothing with less than `spareBytes`.)
    static let freeBytes = 200_000_000, spareBytes = 120_000_000
    /// (a phone sold with 6 GB says 5.6)
    static let plentyBytes: UInt64 = 5_300_000_000
    /// For the timetable (14 MB) and what is unpacked of it (100 MB), with something left.
    static let storageBytes: Int64 = 300_000_000

    /// How much of the map one question may need while the disk is full and it has to lie in memory; 0: as the engine finds right.
    static func ways(_ bytes: UInt64) -> Int {
        bytes >= plentyBytes ? 0 : 150_000
    }
    /// What iOS leaves this app now is enough for a large question.
    static var isFree: Bool { left.map { $0 >= freeBytes } ?? true }
    /// Not even enough for the next one.
    static var isShort: Bool { left.map { $0 < spareBytes } ?? false }
    /// (0: it does not say, as in the simulator)
    private static var left: Int? {
        #if os(iOS)
            let left = os_proc_available_memory()
            return left == 0 ? nil : left
        #else
            return nil
        #endif
    }
}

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
            // (the timetable, and the set of files for everybody, may take as long as they need on a slow line: they end only where nothing comes for a while,
            // `timeoutInterval` of their request)
            let large = URLSession(configuration: config)
            config.timeoutIntervalForResource = 180 // (of the others, what only trickles ends)
            let session = URLSession(configuration: config),
                folder = URL.cachesDirectory.appending(path: "Kante")
            let log = Logger(subsystem: "app.omniroute.santiago", category: "Engine")
            return LocalEngine(.init(
                server: server,
                folder: folder,
                session: { EngineLibrary(folder: folder, noted: $0, $1) },
                get: { r, began in
                    let (data, response) = try await session.data(for: r, upTo: 64 << 20, began: began)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    return (data, http)
                },
                getLarge: { r, part in
                    let (data, response) = try await large.data(for: r, upTo: 64 << 20, part: part)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    return (data, http)
                },
                hasRoom: { EngineRoom.isFree },
                isShort: { EngineRoom.isShort },
                hasStorage: {
                    // (with what iOS would clear for it; where it does not say that, what is free at once)
                    let there = try? URL.cachesDirectory.resourceValues(forKeys: [
                        .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                    ])
                    guard let there else { return true }
                    return max(
                        there.volumeAvailableCapacityForImportantUsage ?? 0,
                        Int64(there.volumeAvailableCapacity ?? 0)
                    ) >= EngineRoom.storageBytes
                },
                log: { log.info("\($0, privacy: .public)") }
            ))
        #else
            return nil
        #endif
    }
}
