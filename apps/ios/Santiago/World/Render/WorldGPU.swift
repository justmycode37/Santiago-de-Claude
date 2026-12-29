import Metal
import os
import simd
import Synchronization

/// The graphics chip as the world uses it: how its pictures are laid out, its big buffers, and which frame is done.
final class WorldGPU {
    nonisolated static let colour = MTLPixelFormat.bgra8Unorm, depth = MTLPixelFormat.depth32Float, samples = 4

    let device: any MTLDevice
    let arena: WorldArena, ring: WorldRing
    /// Nearer or as near wins, and writes (the depth is 1 at the front); the same without writing; behind something; the same, and that is opened down to it; no depth at all.
    let nearest: any MTLDepthStencilState, tested: any MTLDepthStencilState, behind: any MTLDepthStencilState,
        opened: any MTLDepthStencilState, always: any MTLDepthStencilState

    init?(_ device: any MTLDevice) {
        func state(_ compare: MTLCompareFunction, _ writes: Bool) -> (any MTLDepthStencilState)? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let ring = WorldRing(device), let nearest = state(.greaterEqual, true), let tested = state(
                  .greaterEqual,
                  false
              ),
              let behind = state(.less, false), let opened = state(.less, true),
              let always = state(.always, false) else { return nil }
        (self.device, self.ring, self.nearest, self.tested, self.behind, self.opened, self.always) = (
            device,
            ring,
            nearest,
            tested,
            behind,
            opened,
            always
        )
        arena = WorldArena(device)
        // (a program that asks for it needs one also where nothing is left out)
        let d = MTLTextureDescriptor()
        (d.textureType, d.pixelFormat, d.width, d.height, d.arrayLength, d.usage) = (
            .type2DArray,
            .r8Unorm,
            1,
            1,
            1,
            .shaderRead
        )
        uncut = device.makeTexture(descriptor: d)
    }
    /// In the place of `WorldCut.mask` while there is none.
    let uncut: (any MTLTexture)?

    /// What is being made or was, by its text: the stations and the stops are drawn with the same programs. Until all parts are built (`allIsBuilt`).
    private var libraries: [String: Task<any MTLLibrary, any Error>] = [:], pipelines: [Program: Task<
        any MTLRenderPipelineState,
        any Error
    >] = [:]
    /// Source text for libraries opened from the precompiled pack, so `make` can fall back to compiling text once if a function or pipeline fails.
    private var packSources: [ObjectIdentifier: String] = [:]
    /// Deduplicated text-compiled fallback tasks if a precompiled library fails pipeline creation.
    private var textLibraries: [String: Task<any MTLLibrary, any Error>] = [:]
    private struct Program: Hashable { var library: ObjectIdentifier, vertex: String, fragment: String, blend: Blend,
                                           into: Picture, isSilent: Bool
    }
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
    /// Nobody asks for a program again: the text and what was read from it go.
    func allIsBuilt() {
        (libraries, pipelines, packSources, textLibraries) = ([:], [:], [:], [:])
    }

    /// The programs in `source`, which may use all of `WorldShaders.common`.
    func library(_ source: String) async throws -> any MTLLibrary {
        // (between two steps of a part whose world has gone: `WorldRenderer.end`)
        try Task.checkCancellation()
        if let l = libraries[source] { return try await l.value }
        made.libraries += 1
        onLibrary?(source)
        let device = self.device, common = WorldShaders.common, pack = shaderPack, openPack = openShaderPack
        #if DEBUG
            let label = WorldShaderPack
                .name(for: source) ?? String(WorldShaderPack.hash(common: common, source: source).prefix(8))
        #endif
        let task = Task { [weak self] in
            let result = try await WorldShaderPack.load(
                device: device,
                common: common,
                source: source,
                from: pack,
                open: openPack
            )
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
            let label = WorldShaderPack
                .name(for: source) ?? String(WorldShaderPack.hash(common: common, source: source).prefix(8))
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
    func pipeline(
        _ library: any MTLLibrary,
        _ vertex: String,
        _ fragment: String,
        blend: Blend = .none,
        into: Picture = .world,
        isSilent: Bool = false,
        values: MTLFunctionConstantValues? = nil
    ) async throws -> any MTLRenderPipelineState {
        try Task.checkCancellation()
        guard values == nil else { return try await make(library, vertex, fragment, blend, into, isSilent, values) }
        let program = Program(
            library: ObjectIdentifier(library),
            vertex: vertex,
            fragment: fragment,
            blend: blend,
            into: into,
            isSilent: isSilent
        )
        if let p = pipelines[program] { return try await p.value }
        let task = Task { try await make(library, vertex, fragment, blend, into, isSilent, nil) }
        pipelines[program] = task
        return try await task.value
    }

    private func make(
        _ library: any MTLLibrary,
        _ vertex: String,
        _ fragment: String,
        _ blend: Blend,
        _ into: Picture,
        _ isSilent: Bool,
        _ values: MTLFunctionConstantValues?
    ) async throws -> any MTLRenderPipelineState {
        made.pipelines += 1
        let constants = values.map(Constants.init)
        do {
            return try await Self.buildPipeline(device, library, vertex, fragment, blend, into, isSilent, constants)
        } catch {
            guard !Task.isCancelled, let source = packSources[ObjectIdentifier(library)] else { throw error }
            let fallback = try await compiledLibrary(source)
            return try await Self.buildPipeline(device, fallback, vertex, fragment, blend, into, isSilent, constants)
        }
    }

    /// A program of a library that somebody else has, for the map's picture without a world (`FlatLines`).
    static func program(
        _ device: any MTLDevice,
        _ library: any MTLLibrary,
        _ vertex: String,
        _ fragment: String,
        blend: Blend,
        into: Picture
    ) async throws -> any MTLRenderPipelineState {
        try await buildPipeline(device, library, vertex, fragment, blend, into, false, nil)
    }

    /// (nobody writes to them any more)
    private nonisolated struct Constants: @unchecked Sendable { let values: MTLFunctionConstantValues }

    /// (beside the main thread: with constants a function is made anew before there is a program of it)
    @concurrent private nonisolated static func buildPipeline(
        _ device: any MTLDevice,
        _ library: any MTLLibrary,
        _ vertex: String,
        _ fragment: String,
        _ blend: Blend,
        _ into: Picture,
        _ isSilent: Bool,
        _ constants: Constants?
    ) async throws -> any MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.label = fragment
        d.vertexFunction = try constants
            .map { try library.makeFunction(name: vertex, constantValues: $0.values) } ?? library
            .makeFunction(name: vertex)
        d.fragmentFunction = try constants
            .map { try library.makeFunction(name: fragment, constantValues: $0.values) } ?? library
            .makeFunction(name: fragment)
        guard d.vertexFunction != nil, d.fragmentFunction != nil else { throw CocoaError(.featureUnsupported) }
        d.colorAttachments[0].pixelFormat = Self.colour
        d.depthAttachmentPixelFormat = Self.depth
        d.rasterSampleCount = Self.samples
        if into == .map { (d.depthAttachmentPixelFormat, d.stencilAttachmentPixelFormat, d.rasterSampleCount) = (
            .depth32Float_stencil8,
            .depth32Float_stencil8,
            1
        ) }
        // (it only reads what is there, or writes only its depth)
        if isSilent || blend == .unseen { d.colorAttachments[0].writeMask = [] }
        if blend != .none, blend != .unseen {
            let c = d.colorAttachments[0]!
            c.isBlendingEnabled = true
            // (colours are multiplied by their alpha already)
            (
                c.sourceRGBBlendFactor,
                c.destinationRGBBlendFactor,
                c.sourceAlphaBlendFactor,
                c.destinationAlphaBlendFactor
            ) = (.one, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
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
        buffers = (0 ..< Self.turns)
            .compactMap { _ in device.makeBuffer(length: Self.size, options: .storageModeShared) }
        guard buffers.count == Self.turns else { return nil }
    }

    var finished: Int { done.frame.load(ordering: .acquiring) }
    var gpuTime: Double { Double(bitPattern: done.gpu.load(ordering: .relaxed)) }
    var overflowed: Bool { done.overflowed.load(ordering: .relaxed) }
    /// It is seen to: said again only when it happens again.
    func forgetOverflow() {
        done.overflowed.store(false, ordering: .relaxed)
    }
    var failures: Int { done.failures.load(ordering: .relaxed) }
    /// Frames that were lost since this one asked the last time: what they were to copy is not there.
    /// - Parameter told: how many it has been told of, 0 at first
    func lost(_ told: inout Int) -> [Int] {
        guard failures != told else { return [] }
        return done.lost.withLock { l in defer { told = l.count }; return Array(l.dropFirst(told)) }
    }
    #if DEBUG
        /// For the tests: as if the graphics chip had lost that frame.
        func lose(_ frame: Int) {
            done.lost.withLock { $0.append(frame) }; done.failures.add(1, ordering: .relaxed)
        }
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
                if (c.error as? MTLCommandBufferError)?.code == .memoryless { done.overflowed.store(
                    true,
                    ordering: .relaxed
                ) }
            }
            done.frame.store(frame, ordering: .releasing)
            done.gpu.store((c.gpuEndTime - c.gpuStartTime).bitPattern, ordering: .relaxed)
        }
    }

    /// Room for `count` values: where they are in `buffer`, to be filled at once. Without room for them they are left out (nil).
    func room<T: BitwiseCopyable>(_ count: Int,
                                  of type: T.Type = T.self) -> (values: UnsafeMutablePointer<T>, offset: Int)?
    {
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
    nonisolated struct Slice {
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

    init(_ device: any MTLDevice) {
        self.device = device
    }

    var used: Int { blocks.reduce(0) { $0 + $1.parts.used } }
    /// Given back, but not free yet.
    var going: Int { leaving.reduce(0) { $0 + $1.slice.bytes } }
    var held: Int { blocks.reduce(0) { $0 + ($1.buffer?.length ?? 0) } }

    /// nil: the limit is reached. The caller asks again after `pause`: until then those who keep the most have given some back.
    func take(_ bytes: Int) -> Slice? {
        for i in blocks.indices {
            if let buffer = blocks[i].buffer, let r = blocks[i].parts.take(bytes) { return Slice(
                block: i,
                range: r,
                buffer: buffer
            ) }
        }
        let size = max(Self.block, (bytes + 4095) / 4096 * 4096)
        guard held + size <= limit,
              let buffer = device.makeBuffer(length: size, options: .storageModeShared)
        else { isShort = true; return nil }
        buffer.label = "World"
        var parts = RangeAllocator(size: size)
        guard let r = parts.take(bytes) else { return nil }
        let i = blocks.firstIndex { $0.buffer == nil } ?? blocks.count
        if i == blocks.count { blocks.append((buffer, parts)) } else { blocks[i] = (buffer, parts) }
        return Slice(block: i, range: r, buffer: buffer)
    }

    func give(_ slice: Slice, after frame: Int) {
        leaving.append((slice, frame))
    }

    /// At the start of a frame: what no frame reads any more is free.
    func sweep(finished: Int) {
        guard !leaving.isEmpty else { return }
        var kept = 0
        for i in leaving.indices {
            let l = leaving[i]
            if l.frame <= finished { blocks[l.slice.block].parts.give(l.slice.range) }
            else { leaving[kept] = l; kept += 1 }
        }
        leaving.removeLast(leaving.count - kept)
    }

    /// Blocks nothing is in go back to the system.
    func shrink() {
        for i in blocks.indices where blocks[i].parts.used == 0 { blocks[i].buffer = nil }
    }
}
