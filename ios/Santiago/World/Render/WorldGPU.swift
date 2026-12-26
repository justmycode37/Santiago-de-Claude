import Foundation
import Metal
import os
import simd
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

/// The graphics chip as the world uses it: how its pictures are laid out, its big buffers, and which frame is done.
final class WorldGPU {
    nonisolated static let colour = MTLPixelFormat.bgra8Unorm, depth = MTLPixelFormat.depth32Float, samples = 4

    let device: any MTLDevice
    let arena: WorldArena, ring: WorldRing
    /// Nearer or as near wins, and writes (the depth is 1 at the front); the same without writing; behind something; no depth at all.
    let nearest: any MTLDepthStencilState, tested: any MTLDepthStencilState, behind: any MTLDepthStencilState, always: any MTLDepthStencilState

    init?(_ device: any MTLDevice) {
        func state(_ compare: MTLCompareFunction, _ writes: Bool) -> (any MTLDepthStencilState)? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let ring = WorldRing(device), let nearest = state(.greaterEqual, true), let tested = state(.greaterEqual, false),
              let behind = state(.less, false), let always = state(.always, false) else { return nil }
        (self.device, self.ring, self.nearest, self.tested, self.behind, self.always) = (device, ring, nearest, tested, behind, always)
        arena = WorldArena(device)
    }

    /// What is being made or was, by its text: the stations and the stops are drawn with the same programs. Until all parts are built (`allIsBuilt`).
    private var libraries: [String: Task<any MTLLibrary, any Error>] = [:], pipelines: [Program: Task<any MTLRenderPipelineState, any Error>] = [:]
    /// Source text for libraries opened from the precompiled pack, so `make` can fall back to compiling text once if a function or pipeline fails.
    private var packSources: [ObjectIdentifier: String] = [:]
    /// Deduplicated text-compiled fallback tasks if a precompiled library fails pipeline creation.
    private var textLibraries: [String: Task<any MTLLibrary, any Error>] = [:]
    private struct Program: Hashable { var library: ObjectIdentifier, vertex: String, fragment: String, blend: Blend, into: Picture, isSilent: Bool }
    /// How many libraries and programs were made, for the tests.
    private(set) var made = (libraries: 0, pipelines: 0)
    /// How many libraries came from the bundled `.metallib` pack versus runtime text compilation, for the tests.
    private(set) var loaded = (precompiled: 0, compiled: 0)
    /// Where `library(_:)` looks for precompiled `.metallib` files; overridden in tests.
    var shaderPack: WorldShaderPack.Location = .bundle(.main)
    /// Optional hook replacing `device.makeLibrary(URL:)` when opening a pack file; overridden in tests.
    var openShaderPack: (@Sendable (URL) throws -> any MTLLibrary)?
    /// Optional hook called on each new library request, for tests verifying `WorldShaderPack.catalog` coverage.
    var onLibrary: ((String) -> Void)?
    /// Nobody asks for a program again: the text, per-instance tasks, and cached shader libraries go.
    func allIsBuilt() {
        #if canImport(UIKit)
        StartBench.mark("world_all_built")
        #endif
        (libraries, pipelines, packSources, textLibraries) = ([:], [:], [:], [:])
        Self.dropPrewarmCache()
    }

    private static var prewarmTask: Task<Void, Never>?
    private static var memoryObserver: (any NSObjectProtocol)?

    /// Cancels any in-flight shader prewarm and drops cached libraries (e.g. on memory warning when no world is built).
    static func dropPrewarmCache() {
        prewarmTask?.cancel()
        prewarmTask = nil
        libraryCache.withLock { $0.removeAll() }
    }

    /// Pre-loads core 3D shader libraries off the main thread after launch via `WorldShaderPack.load` so nothing is
    /// compiled from text at start when the bundled `.metallib` pack has it. Bounded to two concurrent loads at utility
    /// priority, skipped in Low Power / serious heat, and released on `allIsBuilt()` or memory warnings.
    static func prewarm(
        device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(),
        from location: WorldShaderPack.Location = .bundle(.main),
        entries: [WorldShaderPack.Entry] = WorldShaderPack.catalog,
        sparing: Bool? = nil,
        open: (@Sendable (URL) throws -> any MTLLibrary)? = nil
    ) {
        let p = ProcessInfo.processInfo
        let isSparing = sparing ?? (p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical)
        guard let device, prewarmTask == nil, !isSparing else { return }
        #if canImport(UIKit)
        if memoryObserver == nil {
            memoryObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Self.dropPrewarmCache() } }
        }
        #endif
        let common = WorldShaders.common
        #if canImport(UIKit)
        StartBench.mark("world_prewarm_start")
        #endif
        prewarmTask = Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                let maxConcurrent = 2
                while next < min(maxConcurrent, entries.count) {
                    let entry = entries[next]
                    next += 1
                    let prefix = entry.includesCommon ? common : ""
                    group.addTask { _ = try? await Self.loadLibrary(device: device, common: prefix, source: entry.source, from: location, open: open, useCache: true) }
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, next < entries.count else { break }
                    let entry = entries[next]
                    next += 1
                    let prefix = entry.includesCommon ? common : ""
                    group.addTask { _ = try? await Self.loadLibrary(device: device, common: prefix, source: entry.source, from: location, open: open, useCache: true) }
                }
            }
            #if canImport(UIKit)
            if !Task.isCancelled { StartBench.mark("world_prewarm_done") }
            #endif
        }
    }

    #if DEBUG
    static func awaitPrewarm() async { await prewarmTask?.value }
    #endif

    /// The programs in `source`, which may use all of `WorldShaders.common`.
    func library(_ source: String) async throws -> any MTLLibrary {
        // (between two steps of a part whose world has gone: `WorldRenderer.end`)
        try Task.checkCancellation()
        if let l = libraries[source] { return try await l.value }
        made.libraries += 1
        onLibrary?(source)
        let device = self.device, common = WorldShaders.common, pack = shaderPack, openPack = openShaderPack
        let useCache = openPack == nil && Self.isDefaultPack(pack)
        #if DEBUG
        let label = WorldShaderPack.name(for: source) ?? String(WorldShaderPack.hash(common: common, source: source).prefix(8))
        #endif
        let task = Task { [weak self] in
            let result = try await Self.loadLibrary(device: device, common: common, source: source, from: pack, open: openPack, useCache: useCache)
            #if DEBUG
            let ms = result.seconds * 1000
            let from = result.isPrecompiled ? "pack" : "text"
            Logger(subsystem: "app.omniroute.santiago", category: "World").notice(
                "shader \(label, privacy: .public): \(from, privacy: .public) \(ms, format: .fixed(precision: 1), privacy: .public) ms"
            )
            #endif
            if result.isPrecompiled {
                self?.loaded.precompiled += 1
                self?.packSources[ObjectIdentifier(result.library)] = source
            } else {
                self?.loaded.compiled += 1
            }
            return result.library
        }
        libraries[source] = task
        return try await task.value
    }

    private func compiledLibrary(_ source: String) async throws -> any MTLLibrary {
        try Task.checkCancellation()
        if let existing = textLibraries[source] { return try await existing.value }
        let device = self.device, common = WorldShaders.common
        #if DEBUG
        let label = WorldShaderPack.name(for: source) ?? String(WorldShaderPack.hash(common: common, source: source).prefix(8))
        #endif
        let task = Task { [weak self] in
            let result = try await WorldShaderPack.load(device: device, common: common, source: source, from: .none)
            #if DEBUG
            let ms = result.seconds * 1000
            Logger(subsystem: "app.omniroute.santiago", category: "World").notice(
                "shader \(label, privacy: .public): text \(ms, format: .fixed(precision: 1), privacy: .public) ms"
            )
            #endif
            self?.loaded.compiled += 1
            return result.library
        }
        textLibraries[source] = task
        libraries[source] = task
        return try await task.value
    }

    /// (`unseen`: only its depth is written)
    nonisolated enum Blend: Sendable { case none, over, most, unseen }

    /// What is drawn into: the world's own picture, or the map's, after the world has been put into it (`WorldPart.over`).
    nonisolated enum Picture: Sendable { case world, map }

    /// A program for one of those passes.
    func pipeline(_ library: any MTLLibrary, _ vertex: String, _ fragment: String, blend: Blend = .none, into: Picture = .world, isSilent: Bool = false, values: MTLFunctionConstantValues? = nil) async throws -> any MTLRenderPipelineState {
        try Task.checkCancellation()
        guard values == nil else { return try await make(library, vertex, fragment, blend, into, isSilent, values) }
        let program = Program(library: ObjectIdentifier(library), vertex: vertex, fragment: fragment, blend: blend, into: into, isSilent: isSilent)
        if let p = pipelines[program] { return try await p.value }
        let task = Task { try await make(library, vertex, fragment, blend, into, isSilent, nil) }
        pipelines[program] = task
        return try await task.value
    }

    private func make(_ library: any MTLLibrary, _ vertex: String, _ fragment: String, _ blend: Blend, _ into: Picture, _ isSilent: Bool, _ values: MTLFunctionConstantValues?) async throws -> any MTLRenderPipelineState {
        made.pipelines += 1
        let device = self.device
        let boxed = values.map(UnsafeBox.init)
        do {
            return try await Self.compilePipeline(device: device, library: library, vertex: vertex, fragment: fragment, blend: blend, into: into, isSilent: isSilent, values: boxed)
        } catch {
            guard !Task.isCancelled, let source = packSources[ObjectIdentifier(library)] else { throw error }
            Self.evictCachedLibrary(device: device, common: WorldShaders.common, source: source)
            let fallback = try await compiledLibrary(source)
            return try await Self.compilePipeline(device: device, library: fallback, vertex: vertex, fragment: fragment, blend: blend, into: into, isSilent: isSilent, values: boxed)
        }
    }

    // MARK: Off-main pack loading, pipeline compilation, and library cache

    private nonisolated struct UnsafeBox<T>: @unchecked Sendable { let value: T }
    private nonisolated struct LibraryKey: Hashable, Sendable { var device: UInt; var commonHash: UInt64; var sourceHash: UInt64; var count: Int }
    private nonisolated struct CachedLibrary: Sendable { let library: any MTLLibrary; let isPrecompiled: Bool }

    private nonisolated static let libraryCache = OSAllocatedUnfairLock<[LibraryKey: CachedLibrary]>(initialState: [:])

    private nonisolated static func isDefaultPack(_ location: WorldShaderPack.Location) -> Bool {
        if case let .bundle(bundle, platform) = location {
            return bundle === Bundle.main && platform == WorldShaderPack.platform
        }
        return false
    }

    /// Whether a specific shader source is currently retained in the process-wide cache for `device`.
    static func isLibraryCached(device: any MTLDevice, common: String = WorldShaders.common, source: String) -> Bool {
        let key = LibraryKey(device: UInt(bitPattern: ObjectIdentifier(device)), commonHash: fnv64(common), sourceHash: fnv64(source), count: source.utf8.count)
        return libraryCache.withLock { $0[key] != nil }
    }

    private nonisolated static func evictCachedLibrary(device: any MTLDevice, common: String, source: String) {
        let key = LibraryKey(device: UInt(bitPattern: ObjectIdentifier(device)), commonHash: fnv64(common), sourceHash: fnv64(source), count: source.utf8.count)
        _ = libraryCache.withLock { $0.removeValue(forKey: key) }
    }

    nonisolated static func fnv64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return h
    }

    @concurrent private nonisolated static func loadLibrary(
        device: any MTLDevice,
        common: String,
        source: String,
        from location: WorldShaderPack.Location,
        open: (@Sendable (URL) throws -> any MTLLibrary)?,
        useCache: Bool
    ) async throws -> (library: any MTLLibrary, isPrecompiled: Bool, seconds: Double) {
        try Task.checkCancellation()
        let key = LibraryKey(device: UInt(bitPattern: ObjectIdentifier(device)), commonHash: fnv64(common), sourceHash: fnv64(source), count: source.utf8.count)
        if useCache, let cached = libraryCache.withLock({ $0[key] }) {
            return (cached.library, cached.isPrecompiled, 0)
        }
        let loaded = try await WorldShaderPack.load(device: device, common: common, source: source, from: location, open: open)
        try Task.checkCancellation()
        if useCache {
            libraryCache.withLock {
                if !Task.isCancelled { $0[key] = CachedLibrary(library: loaded.library, isPrecompiled: loaded.isPrecompiled) }
            }
        }
        return loaded
    }

    @concurrent private nonisolated static func compilePipeline(device: any MTLDevice, library: any MTLLibrary, vertex: String, fragment: String, blend: Blend, into: Picture, isSilent: Bool, values: UnsafeBox<MTLFunctionConstantValues>?) async throws -> any MTLRenderPipelineState {
        try Task.checkCancellation()
        let d = MTLRenderPipelineDescriptor()
        d.label = fragment
        d.vertexFunction = try values.map { try library.makeFunction(name: vertex, constantValues: $0.value) } ?? library.makeFunction(name: vertex)
        d.fragmentFunction = try values.map { try library.makeFunction(name: fragment, constantValues: $0.value) } ?? library.makeFunction(name: fragment)
        guard d.vertexFunction != nil, d.fragmentFunction != nil else { throw CocoaError(.featureUnsupported) }
        d.colorAttachments[0].pixelFormat = Self.colour
        d.depthAttachmentPixelFormat = Self.depth
        d.rasterSampleCount = Self.samples
        if into == .map { (d.depthAttachmentPixelFormat, d.stencilAttachmentPixelFormat, d.rasterSampleCount) = (.depth32Float_stencil8, .depth32Float_stencil8, 1) }
        // (it only reads what is there, or writes only its depth)
        if isSilent || blend == .unseen { d.colorAttachments[0].writeMask = [] }
        if blend != .none, blend != .unseen {
            let c = d.colorAttachments[0]!
            c.isBlendingEnabled = true
            // (colours are multiplied by their alpha already)
            (c.sourceRGBBlendFactor, c.destinationRGBBlendFactor, c.sourceAlphaBlendFactor, c.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
            if blend == .most { (c.rgbBlendOperation, c.alphaBlendOperation) = (.max, .max) }
        }
        return try await device.makeRenderPipelineState(descriptor: d)
    }
}

/// Numbers that are new in every frame, in a few buffers that take turns: writing them allocates nothing, and what the
/// graphics chip still reads is not touched.
final class WorldRing {
    private static let turns = 4, size = 1 << 20
    private let buffers: [any MTLBuffer]
    private var turn = 0, used = 0
    /// Frames begun, and frames the graphics chip is done with.
    private(set) var frame = 0
    private let done = Done()

    nonisolated final class Done: Sendable {
        let frame = Atomic<Int>(0)
        /// Seconds the last whole frame took of the graphics chip, map and world.
        let gpu = Atomic<UInt64>(0)
        /// The chip's own memory was not enough for a frame, or a frame was lost for another reason.
        let overflowed = Atomic<Bool>(false), failures = Atomic<Int>(0)
        /// The numbers of the frames that were lost.
        let lost = Mutex<[Int]>([])
    }

    init?(_ device: any MTLDevice) {
        buffers = (0..<Self.turns).compactMap { _ in device.makeBuffer(length: Self.size, options: .storageModeShared) }
        guard buffers.count == Self.turns else { return nil }
    }

    var finished: Int { done.frame.load(ordering: .acquiring) }
    var gpuTime: Double { Double(bitPattern: done.gpu.load(ordering: .relaxed)) }
    var overflowed: Bool { done.overflowed.load(ordering: .relaxed) }
    /// It is seen to: said again only when it happens again.
    func forgetOverflow() { done.overflowed.store(false, ordering: .relaxed) }
    var failures: Int { done.failures.load(ordering: .relaxed) }
    /// Frames that were lost since this one asked the last time: what they were to copy is not there.
    /// - Parameter told: how many it has been told of, 0 at first
    func lost(_ told: inout Int) -> [Int] {
        guard failures != told else { return [] }
        return done.lost.withLock { l in defer { told = l.count }; return Array(l.dropFirst(told)) }
    }
    #if DEBUG
    /// For the tests: as if the graphics chip had lost that frame.
    func lose(_ frame: Int) { done.lost.withLock { $0.append(frame) }; done.failures.add(1, ordering: .relaxed) }
    #endif
    var buffer: any MTLBuffer { buffers[turn] }

    func begin(_ commands: any MTLCommandBuffer) {
        frame += 1
        turn = frame % Self.turns
        used = 0
        commands.addCompletedHandler { [done, frame] c in
            if c.status == .error {
                done.failures.add(1, ordering: .relaxed)
                done.lost.withLock { $0.append(frame) }
                if (c.error as? MTLCommandBufferError)?.code == .memoryless { done.overflowed.store(true, ordering: .relaxed) }
            }
            done.frame.store(frame, ordering: .releasing)
            done.gpu.store((c.gpuEndTime - c.gpuStartTime).bitPattern, ordering: .relaxed)
        }
    }

    /// Room for `count` values: where they are in `buffer`, to be filled at once. Without room for them they are left out (nil).
    func room<T: BitwiseCopyable>(_ count: Int, of type: T.Type = T.self) -> (values: UnsafeMutablePointer<T>, offset: Int)? {
        let at = (used + 255) / 256 * 256, n = max(1, count) * MemoryLayout<T>.stride
        guard at + n <= Self.size else { return nil }
        used = at + n
        return ((buffer.contents() + at).bindMemory(to: T.self, capacity: count), at)
    }

    /// nil: there is no room for it.
    func write<T: BitwiseCopyable>(_ value: T) -> Int? {
        guard let r = room(1, of: T.self) else { return nil }
        r.values.pointee = value
        return r.offset
    }
}

/// Memory for what stays longer than a frame: a few big buffers, handed out in parts. The memory is the processor's and the
/// graphics chip's at once, so an upload is one copy.
final class WorldArena {
    struct Slice {
        let block: Int, range: Range<Int>, buffer: any MTLBuffer
        var offset: Int { range.lowerBound }
        var bytes: Int { range.count }
        var contents: UnsafeMutableRawPointer { buffer.contents() + range.lowerBound }
    }

    static let block = 16 << 20
    private let device: any MTLDevice
    private var blocks: [(buffer: (any MTLBuffer)?, parts: RangeAllocator)] = []
    /// Given back, but perhaps still read by a frame on its way.
    private var leaving: [(slice: Slice, frame: Int)] = []
    /// Bytes at most, of all parts.
    var limit = 192 << 20
    /// Somebody asked for room and there was none: `WorldRenderer` sees to it that there is, and says so.
    var isShort = false
    /// A part has as much as it may have, although there is room: it asks again later, too.
    var isRefused = false
    /// Who found no room asks again after so many seconds: longer and longer while the map stands still and nothing can be given back.
    var pause = WorldArena.soonest
    static let soonest = 2.0, latest = 32.0

    init(_ device: any MTLDevice) { self.device = device }

    var used: Int { blocks.reduce(0) { $0 + $1.parts.used } }
    /// Given back, but not free yet.
    var going: Int { leaving.reduce(0) { $0 + $1.slice.bytes } }
    var held: Int { blocks.reduce(0) { $0 + ($1.buffer?.length ?? 0) } }

    /// nil: the limit is reached. The caller asks again after `pause`: until then those who keep the most have given some back.
    func take(_ bytes: Int) -> Slice? {
        for i in blocks.indices {
            if let buffer = blocks[i].buffer, let r = blocks[i].parts.take(bytes) { return Slice(block: i, range: r, buffer: buffer) }
        }
        let size = max(Self.block, (bytes + 4095) / 4096 * 4096)
        guard held + size <= limit, let buffer = device.makeBuffer(length: size, options: .storageModeShared) else { isShort = true; return nil }
        buffer.label = "World"
        var parts = RangeAllocator(size: size)
        guard let r = parts.take(bytes) else { return nil }
        let i = blocks.firstIndex { $0.buffer == nil } ?? blocks.count
        if i == blocks.count { blocks.append((buffer, parts)) } else { blocks[i] = (buffer, parts) }
        return Slice(block: i, range: r, buffer: buffer)
    }

    func give(_ slice: Slice, after frame: Int) { leaving.append((slice, frame)) }

    /// At the start of a frame: what no frame reads any more is free.
    func sweep(finished: Int) {
        guard !leaving.isEmpty else { return }
        var kept = 0
        for i in leaving.indices {
            let l = leaving[i]
            if l.frame <= finished { blocks[l.slice.block].parts.give(l.slice.range) } else { leaving[kept] = l; kept += 1 }
        }
        leaving.removeLast(leaving.count - kept)
    }

    /// Blocks nothing is in go back to the system.
    func shrink() { for i in blocks.indices where blocks[i].parts.used == 0 { blocks[i].buffer = nil } }
}
