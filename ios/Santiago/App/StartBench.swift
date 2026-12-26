#if DEBUG || SANTIAGO_START_BENCH
import CoreLocation
import Darwin
import Foundation
import os
import QuartzCore
import SwiftUI
import UIKit

/// Launch and map-open timing harness: signposts and `ContinuousClock` stamps from process start through first frame,
/// 3 s main-thread quietness window, and opening the Map page. Compiled ONLY into Debug and `SANTIAGO_START_BENCH`
/// measurement builds — shipping Release builds compile a zero-overhead no-op stub with none of this code.
nonisolated final class StartBench: @unchecked Sendable {
    static let shared = StartBench()

    static let isEnabled: Bool = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-santiago.start-bench") || args.contains("-santiago.start-bench-seed") || args.contains("-santiago.start-bench-warmup") { return true }
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["SANTIAGO_SCENE"], s == "start-bench" || s.hasPrefix("start-bench:") { return true }
        #endif
        return false
    }()

    static let isSeedMode: Bool = ProcessInfo.processInfo.arguments.contains("-santiago.start-bench-seed")
    static let isWarmupMode: Bool = ProcessInfo.processInfo.arguments.contains("-santiago.start-bench-warmup")

    /// Optional explicit delay (in ms after first frame commit) before tapping Map (`-santiago.start-bench-map-at <ms>`).
    static let mapTapDelayMs: Int? = {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-santiago.start-bench-map-at"), idx + 1 < args.count, let ms = Int(args[idx + 1]) {
            return ms
        }
        return nil
    }()

    static let wantsMap: Bool = {
        if mapTapDelayMs != nil { return true }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-santiago.start-bench-map") || args.contains("-santiago.start-bench-map-early") { return true }
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["SANTIAGO_SCENE"], s.hasPrefix("start-bench:map") { return true }
        #endif
        return false
    }()

    static let wantsEarlyMap: Bool = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-santiago.start-bench-map-early") { return true }
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["SANTIAGO_SCENE"], s == "start-bench:map-early" { return true }
        #endif
        return false
    }()

    private static let signposter = OSSignposter(subsystem: "app.omniroute.santiago", category: "Start")
    private static let log = Logger(subsystem: "app.omniroute.santiago", category: "StartBench")

    struct SpanRecord: Codable, Sendable {
        var name: String
        var start_ms: Double
        var dur_ms: Double
        var main: Bool
    }

    struct BlockRecord: Codable, Sendable {
        var at_ms: Double
        var dur_ms: Double
        var tag: String
    }

    struct Report: Codable, Sendable {
        var build: String
        var pre_main_ms: Double
        var marks_ms: [String: Double]
        var total_marks_ms: [String: Double]
        var spans: [SpanRecord]
        var span_totals_ms: [String: Double]
        var now_cards_on_frame1: Bool
        var now_departures_on_frame1: Bool
        var now_cards_count: Int
        var now_departures_count: Int
        var mt_blocks_over_16ms: Int
        var mt_max_block_ms: Double
        var mt_total_busy_3s_ms: Double
        var mt_top_blocks: [BlockRecord]
        var map_open_commit_ms: Double?
        var map_open_max_block_ms: Double?
        var map_open_had_content_frame1: Bool?
        var map_open_flat_whole_ms: Double?
        var map_open_3d_seen_ms: Double?
        var map_open_3d_whole_ms: Double?
        var map_snapshot_status: String?
        var map_top_blocks: [BlockRecord]
        var proc_cpu_first_frame_ms: Double
        var proc_cpu_3s_ms: Double
        var rss_first_frame_mb: Double
        var rss_3s_mb: Double
    }

    private struct State {
        var started = false
        var t0 = ContinuousClock.now
        var preMainMs = 0.0
        var marks: [String: Double] = [:]
        var spans: [SpanRecord] = []
        var activeMainTag = "idle"
        var lastMainTag = "init"
        var firstFrameCommittedMs: Double?
        var firstInteractiveMs: Double?
        var nowCardsCount = 0
        var nowDeparturesCount = 0
        var nowCardsOnFrame1 = false
        var nowDeparturesOnFrame1 = false
        var blocks3s: [BlockRecord] = []
        var totalBusy3sMs = 0.0
        var procCpuFirstFrameMs = 0.0
        var rssFirstFrameMb = 0.0
        var mapTapMs: Double?
        var mapOpenCommitMs: Double?
        var mapOpenMaxBlockMs: Double?
        var mapOpenHadContentFrame1: Bool?
        var mapOpenFlatWholeMs: Double?
        var mapOpen3DSeenMs: Double?
        var mapOpen3DWholeMs: Double?
        var mapSnapshotStatus: String?
        var mapDrawStart: ContinuousClock.Instant?
        var mapDrawPrevTag: String?
        var mapBlocks: [BlockRecord] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    private init() {}

    /// Call on the very first line of `SantiagoApp.init()`.
    static func begin() {
        guard isEnabled else { return }
        let nowMono = ContinuousClock.now
        var tv = timeval()
        gettimeofday(&tv, nil)
        let wallNow = Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6
        let procStart = processStartWallSeconds() ?? wallNow
        let preMain = max(0, (wallNow - procStart) * 1000.0)
        shared.lock.withLock { s in
            guard !s.started else { return }
            s.started = true
            s.t0 = nowMono
            s.preMainMs = preMain
            s.marks["app_init_start"] = 0
        }
        signposter.emitEvent("app_init_start")
    }

    private static func processStartWallSeconds() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
    }

    private func elapsedMs(_ now: ContinuousClock.Instant = .now) -> Double {
        lock.withLock { s in
            guard s.started else { return 0 }
            return Self.durationMs(s.t0.duration(to: now))
        }
    }

    private static func durationMs(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }

    static func mark(_ name: String) {
        guard isEnabled else { return }
        let now = ContinuousClock.now
        let ms = shared.lock.withLock { s -> Double? in
            guard s.started, s.marks[name] == nil else { return nil }
            let ms = durationMs(s.t0.duration(to: now))
            s.marks[name] = ms
            if Thread.isMainThread { s.lastMainTag = name }
            return ms
        }
        if ms != nil { signposter.emitEvent("mark", "\(name, privacy: .public)") }
    }

    /// Measures a synchronous span on any thread. Zero overhead when disabled.
    static func span<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isEnabled else { return try body() }
        let isMain = Thread.isMainThread
        let start = ContinuousClock.now
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("span", id: id, "\(name, privacy: .public)")
        let prevTag: String = isMain ? shared.lock.withLock { s in
            let old = s.activeMainTag
            s.activeMainTag = name
            s.lastMainTag = name
            return old
        } : ""
        defer {
            let end = ContinuousClock.now
            signposter.endInterval("span", state)
            let dur = durationMs(start.duration(to: end))
            shared.lock.withLock { s in
                if isMain { s.activeMainTag = prevTag }
                guard s.started else { return }
                let startMs = durationMs(s.t0.duration(to: start))
                if s.spans.count < 4000 {
                    s.spans.append(SpanRecord(name: name, start_ms: round3(startMs), dur_ms: round3(dur), main: isMain))
                }
            }
        }
        return try body()
    }

    /// Measures an async span (e.g., off-main decoding or network warm).
    static func spanAsync<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        guard isEnabled else { return try await body() }
        let start = ContinuousClock.now
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("span", id: id, "\(name, privacy: .public)")
        defer {
            let end = ContinuousClock.now
            signposter.endInterval("span", state)
            let dur = durationMs(start.duration(to: end))
            shared.lock.withLock { s in
                guard s.started else { return }
                let startMs = durationMs(s.t0.duration(to: start))
                if s.spans.count < 4000 {
                    s.spans.append(SpanRecord(name: name, start_ms: round3(startMs), dur_ms: round3(dur), main: false))
                }
            }
        }
        return try await body()
    }

    static func noteNowCards(count: Int, hasAnswers: Bool) {
        guard isEnabled else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started else { return }
            s.nowCardsCount = max(s.nowCardsCount, count)
            let ms = durationMs(s.t0.duration(to: now))
            if count > 0, s.marks["now_cards_first"] == nil {
                s.marks["now_cards_first"] = ms
                if s.firstFrameCommittedMs == nil { s.nowCardsOnFrame1 = true }
            }
            if hasAnswers, s.marks["now_cards_answered"] == nil {
                s.marks["now_cards_answered"] = ms
                if s.firstFrameCommittedMs == nil { s.nowCardsOnFrame1 = true }
            }
        }
    }

    fileprivate var hasNowDepartures: Bool {
        lock.withLock { $0.nowDeparturesCount > 0 }
    }

    static func noteNowDepartures(stops: Int, services: Int, isOld: Bool) {
        guard isEnabled, stops > 0, services > 0 else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started else { return }
            s.nowDeparturesCount = max(s.nowDeparturesCount, services)
            let ms = durationMs(s.t0.duration(to: now))
            if s.marks["now_departures_first"] == nil {
                s.marks["now_departures_first"] = ms
                if s.firstFrameCommittedMs == nil { s.nowDeparturesOnFrame1 = true }
            }
            if isOld {
                if s.marks["now_departures_cached"] == nil { s.marks["now_departures_cached"] = ms }
            } else {
                if s.marks["now_departures_live"] == nil { s.marks["now_departures_live"] = ms }
            }
        }
    }

    static func noteMapFlatWhole() {
        guard isEnabled else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started else { return }
            let ms = durationMs(s.t0.duration(to: now))
            if s.marks["map_flat_whole"] == nil { s.marks["map_flat_whole"] = ms }
            if let tap = s.mapTapMs, s.mapOpenFlatWholeMs == nil {
                s.mapOpenFlatWholeMs = max(0, ms - tap)
            }
        }
    }

    static func noteWorldSeen() {
        guard isEnabled else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started else { return }
            let ms = durationMs(s.t0.duration(to: now))
            if s.marks["world_3d_seen"] == nil { s.marks["world_3d_seen"] = ms }
            if let tap = s.mapTapMs, s.mapOpen3DSeenMs == nil {
                s.mapOpen3DSeenMs = max(0, ms - tap)
            }
        }
    }

    static func noteMapSnapshot(_ status: @autoclosure () -> String) {
        guard isEnabled else { return }
        let value = status()
        shared.lock.withLock { s in
            if s.mapSnapshotStatus == nil || value == "hit" { s.mapSnapshotStatus = value }
        }
    }

    static func beginMapLibreDraw() {
        guard isEnabled, Thread.isMainThread else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started, s.mapDrawStart == nil else { return }
            s.mapDrawStart = now
            s.mapDrawPrevTag = s.activeMainTag
            s.activeMainTag = "maplibre_draw"
            s.lastMainTag = "maplibre_draw"
        }
    }

    static func endMapLibreDraw(fullyRendered: Bool) {
        guard isEnabled, Thread.isMainThread else { return }
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard let start = s.mapDrawStart else { return }
            s.mapDrawStart = nil
            if let prev = s.mapDrawPrevTag { s.activeMainTag = prev; s.mapDrawPrevTag = nil }
            guard s.started else { return }
            let dur = durationMs(start.duration(to: now))
            if dur >= 4.0, s.spans.count < 4000 {
                let startMs = durationMs(s.t0.duration(to: start))
                s.spans.append(SpanRecord(name: fullyRendered ? "maplibre_draw_whole" : "maplibre_draw", start_ms: round3(startMs), dur_ms: round3(dur), main: true))
            }
        }
    }

    static func noteWorldWhole() {
        guard isEnabled else { return }
        let now = ContinuousClock.now
        let isNew = shared.lock.withLock { s -> Bool in
            guard s.started else { return false }
            let ms = durationMs(s.t0.duration(to: now))
            let first = s.marks["world_3d_whole"] == nil
            if first { s.marks["world_3d_whole"] = ms }
            if let tap = s.mapTapMs, s.mapOpen3DWholeMs == nil {
                s.mapOpen3DWholeMs = max(0, ms - tap)
            }
            return first
        }
        if isNew { signposter.emitEvent("world_3d_whole") }
    }

    fileprivate static func recordFirstFrameCommit() {
        let now = ContinuousClock.now
        let cpu = processCpuMs()
        let rss = physicalFootprintMB()
        let first = shared.lock.withLock { s -> Bool in
            guard s.started, s.firstFrameCommittedMs == nil else { return false }
            let ms = durationMs(s.t0.duration(to: now))
            s.firstFrameCommittedMs = ms
            s.marks["first_frame_commit"] = ms
            s.procCpuFirstFrameMs = cpu
            s.rssFirstFrameMb = rss
            return true
        }
        if first { signposter.emitEvent("first_frame_commit") }
    }

    fileprivate static func recordFirstInteractive() {
        let now = ContinuousClock.now
        let first = shared.lock.withLock { s -> Bool in
            guard s.started, s.firstInteractiveMs == nil else { return false }
            let ms = durationMs(s.t0.duration(to: now))
            s.firstInteractiveMs = ms
            s.marks["first_interactive"] = ms
            return true
        }
        if first { signposter.emitEvent("first_interactive") }
    }

    fileprivate static func recordRunLoopBusy(start: ContinuousClock.Instant, end: ContinuousClock.Instant) {
        let dur = durationMs(start.duration(to: end))
        guard dur > 0 else { return }
        shared.lock.withLock { s in
            guard s.started, let ff = s.firstFrameCommittedMs else { return }
            let startMs = durationMs(s.t0.duration(to: start))
            let endMs = durationMs(s.t0.duration(to: end))
            let tag = s.activeMainTag == "idle" ? s.lastMainTag : s.activeMainTag
            if endMs >= ff && startMs <= ff + 3000.0 {
                s.totalBusy3sMs += dur
                if dur >= 4.0 {
                    s.blocks3s.append(BlockRecord(at_ms: round3(startMs - ff), dur_ms: round3(dur), tag: tag))
                }
            }
            if let tap = s.mapTapMs, endMs >= tap && startMs <= tap + 1500.0 {
                if dur >= 4.0 {
                    s.mapBlocks.append(BlockRecord(at_ms: round3(startMs - tap), dur_ms: round3(dur), tag: tag))
                }
            }
        }
    }

    fileprivate static func noteMapTap(alreadyWhole: Bool, already3DSeen: Bool, already3DWhole: Bool) {
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started else { return }
            let ms = durationMs(s.t0.duration(to: now))
            s.mapTapMs = ms
            s.marks["map_tap"] = ms
            if alreadyWhole { s.mapOpenFlatWholeMs = 0 }
            if already3DSeen { s.mapOpen3DSeenMs = 0 }
            if already3DWhole { s.mapOpen3DWholeMs = 0 }
        }
    }

    fileprivate static func noteMapFirstFrameCommit(hasContent: Bool) {
        let now = ContinuousClock.now
        shared.lock.withLock { s in
            guard s.started, let tap = s.mapTapMs, s.mapOpenCommitMs == nil else { return }
            let ms = durationMs(s.t0.duration(to: now))
            s.mapOpenCommitMs = max(0, ms - tap)
            s.mapOpenHadContentFrame1 = hasContent
            s.marks["map_open_commit"] = ms
        }
    }

    fileprivate static func finishMapWindow() {
        shared.lock.withLock { s in
            let maxB = s.mapBlocks.map(\.dur_ms).max() ?? 0
            s.mapOpenMaxBlockMs = round3(maxB)
        }
    }

    fileprivate static func writeReport() {
        let cpu3s = processCpuMs()
        let rss3s = physicalFootprintMB()
        let report: Report = shared.lock.withLock { s in
            var totals: [String: Double] = [:]
            for (k, v) in s.marks { totals[k] = round3(s.preMainMs + v) }
            var roundedMarks: [String: Double] = [:]
            for (k, v) in s.marks { roundedMarks[k] = round3(v) }
            var spanTotals: [String: Double] = [:]
            for sp in s.spans { spanTotals[sp.name, default: 0] += sp.dur_ms }
            for k in spanTotals.keys { spanTotals[k] = round3(spanTotals[k] ?? 0) }
            let sortedBlocks = s.blocks3s.sorted { $0.dur_ms > $1.dur_ms }
            let over16 = sortedBlocks.count { $0.dur_ms > 16.0 }
            let maxBlock = sortedBlocks.first?.dur_ms ?? 0
            #if DEBUG
            let build = "debug"
            #else
            let build = "release"
            #endif
            return Report(
                build: build,
                pre_main_ms: round3(s.preMainMs),
                marks_ms: roundedMarks,
                total_marks_ms: totals,
                spans: s.spans,
                span_totals_ms: spanTotals,
                now_cards_on_frame1: s.nowCardsOnFrame1,
                now_departures_on_frame1: s.nowDeparturesOnFrame1,
                now_cards_count: s.nowCardsCount,
                now_departures_count: s.nowDeparturesCount,
                mt_blocks_over_16ms: over16,
                mt_max_block_ms: round3(maxBlock),
                mt_total_busy_3s_ms: round3(s.totalBusy3sMs),
                mt_top_blocks: Array(sortedBlocks.prefix(10)),
                map_open_commit_ms: s.mapOpenCommitMs.map(round3),
                map_open_max_block_ms: s.mapOpenMaxBlockMs,
                map_open_had_content_frame1: s.mapOpenHadContentFrame1,
                map_open_flat_whole_ms: s.mapOpenFlatWholeMs.map(round3),
                map_open_3d_seen_ms: s.mapOpen3DSeenMs.map(round3),
                map_open_3d_whole_ms: s.mapOpen3DWholeMs.map(round3),
                map_snapshot_status: s.mapSnapshotStatus,
                map_top_blocks: Array(s.mapBlocks.sorted { $0.dur_ms > $1.dur_ms }.prefix(8)),
                proc_cpu_first_frame_ms: round3(s.procCpuFirstFrameMs),
                proc_cpu_3s_ms: round3(cpu3s),
                rss_first_frame_mb: round3(s.rssFirstFrameMb),
                rss_3s_mb: round3(rss3s)
            )
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(report) else { return }
        let out = URL.temporaryDirectory.appending(path: "start-bench.json")
        try? data.write(to: out, options: .atomic)
        let ff = report.marks_ms["first_frame_commit"] ?? -1
        let inter = report.marks_ms["first_interactive"] ?? -1
        log.notice("start-bench pre=\(report.pre_main_ms, format: .fixed(precision: 1), privacy: .public)ms ff=\(ff, format: .fixed(precision: 1), privacy: .public)ms inter=\(inter, format: .fixed(precision: 1), privacy: .public)ms blocks16=\(report.mt_blocks_over_16ms, privacy: .public) max=\(report.mt_max_block_ms, format: .fixed(precision: 1), privacy: .public)ms")
    }

    private static func round3(_ x: Double) -> Double { (x * 1000.0).rounded() / 1000.0 }

    private static func processCpuMs() -> Double {
        var ru = rusage()
        guard getrusage(RUSAGE_SELF, &ru) == 0 else { return 0 }
        let u = Double(ru.ru_utime.tv_sec) * 1000.0 + Double(ru.ru_utime.tv_usec) / 1000.0
        let s = Double(ru.ru_stime.tv_sec) * 1000.0 + Double(ru.ru_stime.tv_usec) / 1000.0
        return u + s
    }

    private static func physicalFootprintMB() -> Double {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(vm.phys_footprint) / (1024.0 * 1024.0)
    }
}

/// Mounted inside `RootView` only when `StartBench.isEnabled` is true: captures exact first-frame CA commit,
/// first interactive turn, main-thread busy slices over the first 3 s, optional Map tap, and writes `start-bench.json`.
struct StartBenchHost: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    private let monitor = StartBenchMonitor.shared

    var body: some View {
        StartBenchProbe { monitor.attached() }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task { await run() }
    }

    private func run() async {
        if StartBench.isSeedMode {
            await seed()
            return
        }
        // Wait for first frame to commit (up to 5 s safety).
        let waitCommit = ContinuousClock.now + .seconds(5)
        while !monitor.didCommitFirstFrame && ContinuousClock.now < waitCommit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if StartBench.isWarmupMode {
            try? await Task.sleep(for: .milliseconds(100))
            let ok = URL.temporaryDirectory.appending(path: "start-bench-warmup.ok")
            try? Data("ok\n".utf8).write(to: ok, options: .atomic)
            return
        }
        if let explicitDelay = StartBench.mapTapDelayMs {
            if explicitDelay > 0 { try? await Task.sleep(for: .milliseconds(explicitDelay)) }
            await measureMapOpen()
            StartBench.writeReport()
            return
        }
        if StartBench.wantsEarlyMap {
            try? await Task.sleep(for: .milliseconds(150))
            await measureMapOpen()
            StartBench.writeReport()
            return
        }
        // Hold the full 3 s main-thread quietness window after first frame commit.
        try? await Task.sleep(for: .milliseconds(3100))
        if StartBench.wantsMap {
            await measureMapOpen()
        }
        StartBench.writeReport()
    }

    private func measureMapOpen() async {
        let alreadyWhole = app.map.benchIsFlatWhole
        let already3D = app.map.benchIs3DSeen
        let already3DWhole = app.map.benchIs3DWhole
        StartBench.noteMapTap(alreadyWhole: alreadyWhole, already3DSeen: already3D, already3DWhole: already3DWhole)
        monitor.awaitNextCommit {
            let content = app.map.benchHasVisibleContent
            StartBench.noteMapFirstFrameCommit(hasContent: content)
        }
        app.show(.map)
        // Wait up to 6 s for flat whole + 3D seen & complete (and at least 1.6 s to capture map-open blocks).
        let minEnd = ContinuousClock.now + .milliseconds(1600)
        let maxEnd = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < maxEnd {
            let done = app.map.benchIsFlatWhole && (!app.map.in3D || (app.map.benchIs3DSeen && app.map.benchIs3DWhole))
            if done && ContinuousClock.now >= minEnd { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        StartBench.finishMapWindow()
    }

    /// Seeds realistic warm-user state (onboarded, Home/Work, history, add-ons, cached Now + Map tiles/snapshots).
    private func seed() async {
        UserDefaults.standard.set(true, forKey: "santiago.onboarded")
        app.askingLocation = false
        for a in Addon.allCases where !addons.isEnabled(a) { addons.install(a) }
        if search.saved.get(.home) == nil {
            search.saved.setRole(.home, HistoryPlace(title: "Zürich HB", sub: "Station", kind: "stop", origin: "kante", lat: 47.3779, lon: 8.5403, kanteID: "st:Parentch:1:sloid:3000"))
        }
        if search.saved.get(.work) == nil {
            search.saved.setRole(.work, HistoryPlace(title: "Bern Wankdorf", sub: "Station", kind: "stop", origin: "kante", lat: 46.9679, lon: 7.4651, kanteID: "st:Parentch:1:sloid:7007"))
        }
        if search.history.count < 3 {
            search.history.record(place: HistoryPlace(title: "Basel SBB", sub: "Station", kind: "stop", origin: "kante", lat: 47.5476, lon: 7.5895, kanteID: "st:Parentch:1:sloid:10"))
            search.history.record(place: HistoryPlace(title: "Luzern", sub: "Station", kind: "stop", origin: "kante", lat: 47.0502, lon: 8.3102, kanteID: "st:Parentch:1:sloid:5000"))
            search.history.record(place: HistoryPlace(title: "Olten", sub: "Station", kind: "stop", origin: "kante", lat: 47.3519, lon: 7.9077, kanteID: "st:Parentch:1:sloid:218"))
        }
        // Wait up to 8 s for Now to fetch & persist cached cards/departures.
        let nowEnd = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < nowEnd {
            if UserDefaults.standard.data(forKey: "santiago.now.v1") != nil,
               StartBench.shared.hasNowDepartures { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        // Open Map briefly so MapLibre ambient cache, WorldAhead, 3D tiles, MapWarmUp, and any snapshot populate.
        app.show(.map)
        let mapEnd = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < mapEnd {
            if app.map.benchIsFlatWhole && (!app.map.in3D || (app.map.benchIs3DSeen && app.map.benchIs3DWhole)) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let warmEnd = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < warmEnd && MapWarmUp.isDue {
            try? await Task.sleep(for: .milliseconds(200))
        }
        try? await Task.sleep(for: .milliseconds(500))
        app.show(.now)
        let sleepEnd = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < sleepEnd && !app.map.isAsleep {
            try? await Task.sleep(for: .milliseconds(150))
        }
        // Wait for the detached MapSnapshot write (light.json) to land on disk before finishing seed.
        let snapMeta = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "map-snapshots/light.json")
        let snapEnd = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < snapEnd && !FileManager.default.fileExists(atPath: snapMeta.path) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        UserDefaults.standard.synchronize()
        try? await Task.sleep(for: .milliseconds(200))
        let ok = URL.temporaryDirectory.appending(path: "start-bench-seeded.ok")
        try? Data("ok\n".utf8).write(to: ok, options: .atomic)
    }
}

private final class StartBenchMonitor {
    static let shared = StartBenchMonitor()
    private(set) var didCommitFirstFrame = false
    private var attachedToWindow = false
    private var wakeTime: ContinuousClock.Instant?
    private var wakeObserver: CFRunLoopObserver?
    private var preCommitObserver: CFRunLoopObserver?
    private var postCommitObserver: CFRunLoopObserver?
    private var displayLink: CADisplayLink?
    private var nextCommitHook: (() -> Void)?

    private init() { installObservers() }

    isolated deinit {
        if let o = wakeObserver { CFRunLoopObserverInvalidate(o) }
        if let o = preCommitObserver { CFRunLoopObserverInvalidate(o) }
        if let o = postCommitObserver { CFRunLoopObserverInvalidate(o) }
        displayLink?.invalidate()
    }

    func attached() {
        guard !attachedToWindow else { return }
        attachedToWindow = true
        StartBench.mark("window_attached")
        let link = CADisplayLink(target: DisplayTarget { [weak self] in
            StartBench.mark("first_vsync")
            self?.displayLink?.invalidate()
            self?.displayLink = nil
        }, selector: #selector(DisplayTarget.fire))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func awaitNextCommit(_ body: @escaping () -> Void) {
        nextCommitHook = body
    }

    private func installObservers() {
        let main = CFRunLoopGetMain()
        wakeObserver = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.entry.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.wakeTime = .now }
        }
        // Before Core Animation commits (order 0): lets us track commit start if needed.
        preCommitObserver = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.attachedToWindow, !self.didCommitFirstFrame else { return }
                StartBench.mark("first_frame_pre_commit")
            }
        }
        // Immediately AFTER Core Animation's transaction commit observer (order 2_000_000): exact frame commit completion!
        postCommitObserver = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = ContinuousClock.now
                if let wake = self.wakeTime {
                    StartBench.recordRunLoopBusy(start: wake, end: now)
                    self.wakeTime = nil
                }
                if let hook = self.nextCommitHook {
                    self.nextCommitHook = nil
                    hook()
                }
                if self.attachedToWindow, !self.didCommitFirstFrame {
                    self.didCommitFirstFrame = true
                    StartBench.recordFirstFrameCommit()
                    // Schedule an immediate main-queue probe to mark when the first user tap can execute.
                    DispatchQueue.main.async {
                        StartBench.recordFirstInteractive()
                    }
                }
            }
        }
        if let o = wakeObserver { CFRunLoopAddObserver(main, o, .commonModes) }
        if let o = preCommitObserver { CFRunLoopAddObserver(main, o, .commonModes) }
        if let o = postCommitObserver { CFRunLoopAddObserver(main, o, .commonModes) }
    }

    private final class DisplayTarget: NSObject {
        let onFire: () -> Void
        init(_ onFire: @escaping () -> Void) { self.onFire = onFire }
        @objc func fire() { onFire() }
    }
}

private struct StartBenchProbe: UIViewRepresentable {
    let onAttached: () -> Void

    func makeUIView(context: Context) -> ProbeView { ProbeView(onAttached: onAttached) }
    func updateUIView(_ view: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        let onAttached: () -> Void
        init(onAttached: @escaping () -> Void) {
            self.onAttached = onAttached
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttached() }
        }
    }
}
#else
/// Zero-overhead no-op stub compiled into shipping Release builds (no benchmark flags, no seeding, no observers).
nonisolated enum StartBench {
    static let isEnabled = false
    @inline(__always) static func begin() {}
    @inline(__always) static func mark(_ name: String) {}
    @inline(__always) static func span<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
    @inline(__always) static func spanAsync<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T { try await body() }
    @inline(__always) static func noteNowCards(count: Int, hasAnswers: Bool) {}
    @inline(__always) static func noteNowDepartures(stops: Int, services: Int, isOld: Bool) {}
    @inline(__always) static func noteMapFlatWhole() {}
    @inline(__always) static func noteMapSnapshot(_ status: @autoclosure () -> String) {}
    @inline(__always) static func beginMapLibreDraw() {}
    @inline(__always) static func endMapLibreDraw(fullyRendered: Bool) {}
    @inline(__always) static func noteWorldSeen() {}
    @inline(__always) static func noteWorldWhole() {}
}
#endif
