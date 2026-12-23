import Foundation
import Metal
import os
import simd
import Synchronization

/// The graphics chip as the world uses it: how its pictures are laid out, its big buffers, and which frame is done.
final class WorldGPU {
    nonisolated static let colour = MTLPixelFormat.bgra8Unorm, depth = MTLPixelFormat.depth32Float, samples = 4

    let device: any MTLDevice
    let arena: WorldArena, ring: WorldRing
    /// Nearer or as near wins, and writes (the depth is 1 at the front); the same without writing; behind something; no depth at all.
    let nearest: any MTLDepthStencilState, tested: any MTLDepthStencilState, behind: any MTLDepthStencilState, always: any MTLDepthStencilState
    /// Metal 3 GPU-driven indirect command buffer encoder (nil on simulator or older/virtual GPUs).
    let supportsICB: Bool
    private(set) var icb: WorldICB?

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
        #if targetEnvironment(simulator)
        supportsICB = false
        #else
        supportsICB = device.supportsFamily(.apple6) && device.argumentBuffersSupport == .tier2
            && !device.name.contains("Paravirtual") && ProcessInfo.processInfo.environment["WORLD_NO_ICB"] != "1"
        #endif
        arena = WorldArena(device)
    }

    /// Builds the compute encoder for indirect draw batches once in the background; falls back to direct draws on error.
    func buildICB() async {
        guard supportsICB, icb == nil else { return }
        icb = try? await WorldICB(device)
    }

    /// The programs in `source`, which may use all of `WorldShaders.common`.
    func library(_ source: String) async throws -> any MTLLibrary {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        return try await device.makeLibrary(source: WorldShaders.common + source, options: options)
    }

    enum Blend { case none, over, most }

    /// A program for the world's pass.
    func pipeline(_ library: any MTLLibrary, _ vertex: String, _ fragment: String, blend: Blend = .none, values: MTLFunctionConstantValues? = nil, indirect: Bool = false) async throws -> any MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.label = fragment
        d.vertexFunction = try values.map { try library.makeFunction(name: vertex, constantValues: $0) } ?? library.makeFunction(name: vertex)
        d.fragmentFunction = try values.map { try library.makeFunction(name: fragment, constantValues: $0) } ?? library.makeFunction(name: fragment)
        guard d.vertexFunction != nil, d.fragmentFunction != nil else { throw CocoaError(.featureUnsupported) }
        d.colorAttachments[0].pixelFormat = Self.colour
        d.depthAttachmentPixelFormat = Self.depth
        d.rasterSampleCount = Self.samples
        d.supportIndirectCommandBuffers = indirect && icb != nil
        if blend != .none {
            let c = d.colorAttachments[0]!
            c.isBlendingEnabled = true
            // (colours are multiplied by their alpha already)
            (c.sourceRGBBlendFactor, c.destinationRGBBlendFactor, c.sourceAlphaBlendFactor, c.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
            if blend == .most { (c.rgbBlendOperation, c.alphaBlendOperation) = (.max, .max) }
        }
        return try await device.makeRenderPipelineState(descriptor: d)
    }
}

/// GPU-driven indirect draw encoder: parts append compact draw descriptors during `before`, one tiny compute dispatch
/// fills the turn's private `MTLIndirectCommandBuffer`, and each pass executes whole groups in a single CPU call.
final class WorldICB {
    static let turns = 4, capacity = 4096

    struct Command: BitwiseCopyable {
        var vb0: UInt64 = 0, vb1: UInt64 = 0, vb2: UInt64 = 0, vb3: UInt64 = 0, vb4: UInt64 = 0
        var fb0: UInt64 = 0, fb1: UInt64 = 0, fb2: UInt64 = 0
        var indexBuffer: UInt64 = 0
        var indexCount: UInt32 = 0, instanceCount: UInt32 = 1, indexType: UInt32 = 0, pad: UInt32 = 0
    }
    private struct Box: BitwiseCopyable { var id: MTLResourceID }

    private let buffers: [any MTLIndirectCommandBuffer]
    private let pipeline: any MTLComputePipelineState
    private var commands: [Command] = []
    private var turn = 0
    private(set) var worldAddress: UInt64 = 0, groundAddress: UInt64 = 0

    var buffer: any MTLIndirectCommandBuffer { buffers[turn] }
    var count: Int { commands.count }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct ICBBox { command_buffer icb; };
    struct IndirectDraw {
        uint64_t vb0, vb1, vb2, vb3, vb4;
        uint64_t fb0, fb1, fb2;
        uint64_t indexBuffer;
        uint indexCount, instanceCount, indexType, pad;
    };
    static_assert(sizeof(IndirectDraw) == \(MemoryLayout<Command>.stride), "as in Swift");
    kernel void encodeIndirectDraws(
        uint id [[thread_position_in_grid]],
        constant ICBBox& box [[buffer(0)]],
        const device IndirectDraw* draws [[buffer(1)]],
        constant uint& count [[buffer(2)]]
    ) {
        if (id >= count) return;
        render_command cmd(box.icb, id);
        cmd.reset();
        const device IndirectDraw& d = draws[id];
        if (d.indexCount == 0 || d.instanceCount == 0) return;
        if (d.vb0) cmd.set_vertex_buffer(reinterpret_cast<const device void*>(d.vb0), 0);
        if (d.vb1) cmd.set_vertex_buffer(reinterpret_cast<const device void*>(d.vb1), 1);
        if (d.vb2) cmd.set_vertex_buffer(reinterpret_cast<const device void*>(d.vb2), 2);
        if (d.vb3) cmd.set_vertex_buffer(reinterpret_cast<const device void*>(d.vb3), 3);
        if (d.vb4) cmd.set_vertex_buffer(reinterpret_cast<const device void*>(d.vb4), 4);
        if (d.fb0) cmd.set_fragment_buffer(reinterpret_cast<const device void*>(d.fb0), 0);
        if (d.fb1) cmd.set_fragment_buffer(reinterpret_cast<const device void*>(d.fb1), 1);
        if (d.fb2) cmd.set_fragment_buffer(reinterpret_cast<const device void*>(d.fb2), 2);
        if (d.indexType == 0) {
            cmd.draw_indexed_primitives(primitive_type::triangle, d.indexCount,
                reinterpret_cast<const device ushort*>(d.indexBuffer), d.instanceCount, 0, 0);
        } else {
            cmd.draw_indexed_primitives(primitive_type::triangle, d.indexCount,
                reinterpret_cast<const device uint*>(d.indexBuffer), d.instanceCount, 0, 0);
        }
    }
    """

    init(_ device: any MTLDevice) async throws {
        let d = MTLIndirectCommandBufferDescriptor()
        d.commandTypes = [.drawIndexed]
        d.inheritBuffers = false
        d.inheritPipelineState = true
        d.maxVertexBufferBindCount = 5
        d.maxFragmentBufferBindCount = 3
        let bufs = (0..<Self.turns).compactMap { _ in device.makeIndirectCommandBuffer(descriptor: d, maxCommandCount: Self.capacity, options: .storageModePrivate) }
        guard bufs.count == Self.turns else { throw CocoaError(.featureUnsupported) }
        let lib = try await device.makeLibrary(source: Self.source, options: nil)
        guard let fn = lib.makeFunction(name: "encodeIndirectDraws") else { throw CocoaError(.featureUnsupported) }
        pipeline = try await device.makeComputePipelineState(function: fn)
        buffers = bufs
        commands.reserveCapacity(Self.capacity)
    }

    func begin(frame: Int, world: UInt64, ground: UInt64) {
        turn = frame % Self.turns
        worldAddress = world
        groundAddress = ground
        commands.removeAll(keepingCapacity: true)
    }

    @discardableResult func add(_ cmd: Command) -> Bool {
        guard commands.count < Self.capacity else { return false }
        commands.append(cmd)
        return true
    }

    func encode(_ cb: any MTLCommandBuffer, ring: WorldRing) {
        let n = commands.count
        guard n > 0, let room = ring.room(n, of: Command.self), let ce = cb.makeComputeCommandEncoder() else { return }
        commands.withUnsafeBufferPointer { if let src = $0.baseAddress { room.values.update(from: src, count: n) } }
        ce.label = "WorldICB"
        ce.useResource(buffer, usage: .write)
        ce.setComputePipelineState(pipeline)
        var box = Box(id: buffer.gpuResourceID), count = UInt32(n)
        ce.setBytes(&box, length: MemoryLayout<Box>.stride, index: 0)
        ce.setBuffer(ring.buffer, offset: room.offset, index: 1)
        ce.setBytes(&count, length: 4, index: 2)
        let tg = min(64, n)
        ce.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
        ce.endEncoding()
    }
}

/// Numbers that are new in every frame, in a few buffers that take turns: writing them allocates nothing, and what the
/// graphics chip still reads is not touched.
final class WorldRing {
    private static let turns = 4, size = 2 << 20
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
        /// The numbers of the frames that were lost since somebody asked.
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
    private var told = 0
    /// Frames that were lost since the last time: what they were to copy is not there.
    func lost() -> [Int] {
        guard failures != told else { return [] }
        return done.lost.withLock { l in told += l.count; defer { l = [] }; return l }
    }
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

    init(_ device: any MTLDevice) { self.device = device }

    var used: Int { blocks.reduce(0) { $0 + $1.parts.used } }
    var held: Int { blocks.reduce(0) { $0 + ($1.buffer?.length ?? 0) } }
    var hasLeaving: Bool { !leaving.isEmpty }
    var buffers: [any MTLBuffer] { blocks.compactMap(\.buffer) }

    /// nil: the limit is reached. The caller gives something back and asks again in a later frame.
    func take(_ bytes: Int) -> Slice? {
        for i in blocks.indices {
            if let buffer = blocks[i].buffer, let r = blocks[i].parts.take(bytes) { return Slice(block: i, range: r, buffer: buffer) }
        }
        let size = max(Self.block, (bytes + 4095) / 4096 * 4096)
        guard held + size <= limit, let buffer = device.makeBuffer(length: size, options: .storageModeShared) else { return nil }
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
