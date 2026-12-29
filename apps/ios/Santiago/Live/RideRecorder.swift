import Foundation
import Observation
import StoreKit
import UIKit

/// Records rides, for who tests the app (Settings › Ride recording; docs/live.md): what the recognition of the own vehicle got and what it made of it (`RideLog`). The file stays on this iPhone, in no backup, and nothing sends it:
/// its owner may share it by hand. In TestFlight's app one begins whenever the app comes into sight, until somebody turns that off; in a debug build it is off until it is turned on. Each ends by itself (`RideKeeping`), and with the app.
@Observable
final class RideRecorder {
    static let shared = RideRecorder()

    private(set) var isOn = false
    private(set) var files: [Kept] = []
    /// It begins by itself here (`RideKeeping.isByItself`), and whether somebody turned that off.
    private(set) var isByItself = false
    private(set) var isTurnedOff: Bool
    struct Kept: Identifiable, Equatable { var url: URL, began: Date, bytes: Int; var id: URL { url } }

    /// The tracker begins anew with it, so that what is replayed begins as this one did (`OwnVehicle`).
    @ObservationIgnored var begins: () -> Void = {}
    /// The app comes into sight, or goes out of it, while it records.
    @ObservationIgnored var comes: (Bool) -> Void = { _ in }

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    private static let offKey = "santiago.rides.off"
    @ObservationIgnored private var file: RideFile?
    @ObservationIgnored private var began = 0.0
    @ObservationIgnored private var leftAt: Double?
    @ObservationIgnored private var wasIn = false
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(
        folder: URL = URL.applicationSupportDirectory.appending(path: "Rides", directoryHint: .isDirectory),
        defaults: UserDefaults = .standard
    ) {
        self.folder = folder
        self.defaults = defaults
        isTurnedOff = defaults.bool(forKey: Self.offKey)
    }

    /// The app starts: what is too old goes, now and whenever it comes into sight again.
    func appStarts(_ center: NotificationCenter = .default) {
        // (the app's first picture does not wait for the folder to be looked through)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.clean()
        }
        for (n, isInFront) in [
            (UIApplication.willEnterForegroundNotification, true),
            (UIApplication.didEnterBackgroundNotification, false)
        ] {
            center.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if isInFront { self.clean(); self.beginByItself() }
                    if self.isOn { self.comes(isInFront) }
                    // (out of sight it may be ended without a word)
                    if !isInFront { self.file?.flush() }
                }
            }
        }
        center
            .addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.file?.flush() }
            }
        Task {
            let origin = await Self.origin()
            goes(with: origin)
            // (iOS may have started it out of sight: then it begins when it comes into sight)
            begins(in: origin, isInFront: UIApplication.shared.applicationState != .background)
        }
    }

    // MARK: Whether there is such a thing

    /// Who tested the app may have the App Store's now: there what was recorded goes.
    func goes(with origin: RideKeeping.Origin) {
        if origin == .appStore { deleteAll() }
    }

    /// Where this app came from: a debug build, TestFlight or the App Store, as Apple has signed it. What cannot be told for sure is not known.
    static func origin() async -> RideKeeping.Origin {
        #if DEBUG
            return .debug
        #else
            guard case .verified(let app)? = try? await AppTransaction.shared else { return .unknown }
            switch app.environment {
            case .sandbox: return .testFlight
            case .production: return .appStore
            default: return .unknown
            }
        #endif
    }

    // MARK: On and off

    /// Whether the switch in Settings is on: a recording that has ended by itself is followed by the next one.
    var isWanted: Bool { isByItself ? !isTurnedOff : isOn }

    /// By hand, in Settings: it stays so.
    func turn(_ on: Bool) {
        isTurnedOff = !on
        defaults.set(!on, forKey: Self.offKey)
        if on { start() } else { stop() }
    }

    func begins(in origin: RideKeeping.Origin, isInFront: Bool) {
        isByItself = RideKeeping.isByItself(origin)
        if isInFront { beginByItself() }
    }

    private func beginByItself() {
        if isByItself, !isTurnedOff { start() }
    }

    func start() {
        guard !isOn else { return }
        clean()
        let now = Date()
        guard let new = RideFile(in: folder, at: now) else { return }
        (file, began, leftAt, wasIn, isOn) = (new, now.timeIntervalSince1970, nil, false, true)
        note(
            .head(.init(
                app: WorldDiary.app,
                system: ProcessInfo.processInfo.operatingSystemVersionString,
                began: began
            )),
            at: began
        )
        begins()
        // (it ends also where no fix comes any more)
        watch = Task { [weak self] in
            while self?.isOn == true {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.endIfOver()
            }
        }
        look()
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        watch?.cancel()
        file?.close()
        file = nil
        look()
    }

    /// (what is not asked for costs nothing: `what` is only made while it records)
    func note(_ what: @autoclosure () -> RideLog.Event, at t: Double) {
        guard isOn, let file else { return }
        file.write(what(), at: t)
    }

    /// What the tracker thinks now, and whether that is the end of the ride.
    func note(_ said: RideLog.Said, at t: Double, hasPlan: Bool) {
        note(.said(said), at: t)
        let now = Date().timeIntervalSince1970
        if said.id != nil { (wasIn, leftAt) = (true, nil) } else if wasIn, !hasPlan, leftAt == nil { leftAt = now }
        if hasPlan { leftAt = nil }
        endIfOver(now)
    }

    /// Looks whether it has to end; also without a fix.
    func endIfOver(_ now: Double = Date().timeIntervalSince1970) {
        guard isOn, let file else { return }
        if file.hasFailed || RideKeeping.isOver(began: began, leftAt: leftAt, bytes: file.bytes, now: now) { stop() }
    }

    // MARK: What is kept

    /// Reads which there are.
    func look() {
        files = Self.all(folder).sorted { $0.began > $1.began }
    }

    /// Deletes what is too old or too much. (Also in an app that no longer offers it.)
    func clean(now: Date = .now) {
        Self.clean(folder, now: now)
        look()
    }

    func delete(_ f: Kept) {
        try? FileManager.default.removeItem(at: f.url)
        look()
    }

    func deleteAll() {
        stop()
        try? FileManager.default.removeItem(at: folder)
        look()
    }

    private static func all(_ folder: URL) -> [Kept] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .compactMap { url in
                RideFile.began(url)
                    .map { .init(
                        url: url,
                        began: $0,
                        bytes: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    ) }
            }
    }
    private static func clean(_ folder: URL, now: Date) {
        let all = all(folder)
        let old = RideKeeping.toDelete(
            all.map { .init(name: $0.url.lastPathComponent, began: $0.began.timeIntervalSince1970, bytes: $0.bytes) },
            now: now.timeIntervalSince1970
        )
        for f in old { try? FileManager.default.removeItem(at: folder.appending(path: f.name)) }
    }
}

/// The file of a recording that runs. It is written on a queue of its own, in the order it was told, and many lines at a time: an app that is ended without a word
/// loses the last seconds (`waitsS`) at most.
nonisolated final class RideFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "santiago.ride", qos: .utility)
    private let lock = NSLock()
    // (only on the queue)
    private var handle: FileHandle?, writer = RideLog.Writer()
    /// What was told and is not in the file yet, and since when.
    private var waiting = Data(), since: DispatchTime?
    // (under the lock)
    private var size = 0, failed = false

    /// What waits is written after so many seconds (the system may take a little longer: 15 in all), or once it is so large (bytes).
    static let waitsS = 12.0, most = 16_384

    /// Also what is not in the file yet.
    var bytes: Int { lock.withLock { size } }
    /// It could not be written: the iPhone is full, perhaps.
    var hasFailed: Bool { lock.withLock { failed } }

    private static let name = "ride-", ending = ".jsonl"

    /// nil: there is no room for it, or it may not be made.
    init?(in folder: URL, at now: Date) {
        var folder = folder
        // (it is written with the phone locked too: opened before that, it can be, and nobody can open it then)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUnlessOpen]
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: protection
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            var url = folder.appending(path: "\(Self.name)\(Int(now.timeIntervalSince1970))\(Self.ending)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: protection)
            else { return nil }
            try url.setResourceValues(values)
            handle = try FileHandle(forWritingTo: url)
        } catch { return nil }
    }

    /// When a recording began, by its name; nil: it is none.
    static func began(_ url: URL) -> Date? {
        let n = url.lastPathComponent
        guard n.hasPrefix(name), n.hasSuffix(ending) else { return nil }
        return Double(n.dropFirst(name.count).dropLast(ending.count)).map(Date.init(timeIntervalSince1970:))
    }

    func write(_ what: RideLog.Event, at t: Double) {
        queue.async { [self] in
            guard handle != nil, !hasFailed else { return }
            let data = writer.write(what, at: t), now = DispatchTime.now()
            guard !data.isEmpty else { return }
            waiting.append(data)
            lock.withLock { size += data.count }
            if since == nil {
                since = now
                // (also where nothing more is told)
                queue.asyncAfter(deadline: now + Self.waitsS) { [weak self] in self?.empty(ifSince: now) }
            }
            if waiting.count >= Self.most || now >= since! + Self.waitsS { empty() }
        }
    }

    /// (only on the queue)
    /// - Parameter then: only what has waited since then; nil: whatever waits
    private func empty(ifSince then: DispatchTime? = nil) {
        guard since != nil, then == nil || since == then else { return }
        defer { (waiting, since) = (Data(), nil) }
        guard let handle, !hasFailed else { return }
        do { try handle.write(contentsOf: waiting) } catch { lock.withLock { failed = true } }
    }

    /// All that was told so far is in the file once this is done.
    func flush() {
        queue.sync { empty() }
    }

    /// (what was told before is written first)
    func close() {
        queue.sync { empty(); try? handle?.close(); handle = nil }
    }
}
