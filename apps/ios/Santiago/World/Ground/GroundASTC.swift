import Foundation
import Metal
import os
import simd

/// Fast Metal compute ASTC 4×4 LDR RGBA encoder for `528×528` 4-mip ground pages.
///
/// Compresses each 4×4 RGBA block into 16 bytes (4.0× smaller than BGRA8 across VRAM, disk cache, and staging buffers):
/// - Solid 4×4 blocks emit an ASTC Void-Extent block (100% bit-exact 8-bit RGBA, preserving exact flat-map background & water).
/// - Varying blocks emit a 1-partition CEM 12 (LDR RGBA Direct) block with exact 8-bit RGBA endpoints and 6-level (`1 bit + trit`)
///   BISE weights chosen along the 4D RGBA principal axis with 1-step closed-form least-squares endpoint refinement.
/// - Blocks with the water's edge in them, where that is nearer to the picture, keep the water's share (alpha) apart from the colour (`twoPlanes`).
///   On one line the share, 0 or 255, outweighs every colour, and a road's edge along a shore came out in blots of 4×4 points.
final class GroundASTC: @unchecked Sendable {
    nonisolated struct MipLayout: Sendable {
        let level: Int, width: Int, height: Int, blocksX: Int, blocksY: Int, offset: Int, bytesPerRow: Int,
            bytesPerImage: Int
    }

    /// Exact 4-mip ASTC 4×4 byte layout for a `528×528` ground page (`370,528` bytes total vs `1,481,040` BGRA8).
    nonisolated static let mips: [MipLayout] = {
        var out: [MipLayout] = []
        var offset = 0
        for level in 0 ..< 4 {
            let w = max(1, GroundPages.full >> level), h = max(1, GroundPages.full >> level)
            let bx = (w + 3) / 4, by = (h + 3) / 4
            let bpr = bx * 16, bpi = bpr * by
            out.append(MipLayout(
                level: level,
                width: w,
                height: h,
                blocksX: bx,
                blocksY: by,
                offset: offset,
                bytesPerRow: bpr,
                bytesPerImage: bpi
            ))
            offset += bpi
        }
        return out
    }()

    nonisolated static let pageBytes: Int = mips.reduce(0) { $0 + $1.bytesPerImage }

    private nonisolated static let supportCache = OSAllocatedUnfairLock<[ObjectIdentifier: Bool]>(initialState: [:])
    private nonisolated static let pipelineCache =
        OSAllocatedUnfairLock<[ObjectIdentifier: any MTLComputePipelineState]>(initialState: [:])

    /// Runtime capability check for hardware `.astc_4x4_ldr` textures (true on all Apple Silicon Macs and Apple2+ iPhones; false on software/unsupported devices).
    nonisolated static func isSupported(_ device: any MTLDevice) -> Bool {
        let key = ObjectIdentifier(device)
        if let cached = supportCache.withLock({ $0[key] }) { return cached }
        let supported: Bool
        if device.supportsFamily(.apple2) {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .astc_4x4_ldr,
                width: 4,
                height: 4,
                mipmapped: false
            )
            d.usage = .shaderRead
            d.storageMode = .private
            supported = device.makeTexture(descriptor: d) != nil
        } else { supported = false }
        supportCache.withLock { $0[key] = supported }
        return supported
    }

    private nonisolated let pipeline: any MTLComputePipelineState
    /// Reusable `528×528` 4-mip BGRA8 texture for GPU mipmap generation + ASTC encoding of freshly drawn cold pages (1.48 MB).
    nonisolated let scratch: any MTLTexture

    private init(pipeline: any MTLComputePipelineState, scratch: any MTLTexture) {
        (self.pipeline, self.scratch) = (pipeline, scratch)
    }

    /// Asynchronously compiles the ASTC 4×4 compute pipeline through `gpu.library(...)` off the main actor, and tries it out.
    static func build(_ gpu: WorldGPU) async -> GroundASTC? {
        guard Self.isSupported(gpu.device) else { return nil }
        let key = ObjectIdentifier(gpu.device)
        let pso: any MTLComputePipelineState
        if let cached = Self.pipelineCache.withLock({ $0[key] }) {
            pso = cached
        } else {
            guard let lib = try? await gpu.library(Self.shaderSource),
                  let fn = lib.makeFunction(name: "astcEncode4x4"),
                  let made = try? await gpu.device.makeComputePipelineState(function: fn) else { return nil }
            Self.pipelineCache.withLock { $0[key] = made }
            pso = made
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: GroundPages.full,
            height: GroundPages.full,
            mipmapped: true
        )
        d.mipmapLevelCount = 4
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let scratch = gpu.device.makeTexture(descriptor: d) else { return nil }
        scratch.label = "GroundASTCScratch"
        let made = GroundASTC(pipeline: pso, scratch: scratch)
        await made.tryOut(gpu.device)
        return made
    }

    private struct Params {
        var width: UInt32, height: UInt32, blocksX: UInt32, mipLevel: UInt32
    }

    /// Encodes all 4 mips of `source` (defaults to `scratch`) into `destination` (`>= GroundASTC.pageBytes`).
    nonisolated func encode(
        from source: (any MTLTexture)? = nil,
        into destination: any MTLBuffer,
        commands: any MTLCommandBuffer
    ) {
        guard let enc = commands.makeComputeCommandEncoder() else { return }
        enc.label = "GroundASTCEncode"
        enc.setComputePipelineState(pipeline)
        enc.setTexture(source ?? scratch, index: 0)
        for m in Self.mips {
            var p = Params(
                width: UInt32(m.width),
                height: UInt32(m.height),
                blocksX: UInt32(m.blocksX),
                mipLevel: UInt32(m.level)
            )
            enc.setBuffer(destination, offset: m.offset, index: 0)
            enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 1)
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let groups = MTLSize(width: (m.blocksX + 7) / 8, height: (m.blocksY + 7) / 8, depth: 1)
            enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
        }
        enc.endEncoding()
    }

    /// Runs one page through it, off the main thread: what Metal makes at the first use falls into no frame.
    @concurrent private nonisolated func tryOut(_ device: any MTLDevice) async {
        let n = GroundPages.full
        guard let raw = device.makeBuffer(length: n * n * 4, options: .storageModePrivate),
              let encoded = device.makeBuffer(
                  length: Self.pageBytes,
                  options: .storageModePrivate
              ),
              let commands = device.makeCommandQueue()?.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(
            from: raw,
            sourceOffset: 0,
            sourceBytesPerRow: n * 4,
            sourceBytesPerImage: n * n * 4,
            sourceSize: MTLSize(width: n, height: n, depth: 1),
            to: scratch,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        blit.generateMipmaps(for: scratch)
        blit.endEncoding()
        encode(into: encoded, commands: commands)
        await withCheckedContinuation { done in
            commands.addCompletedHandler { _ in done.resume() }
            commands.commit()
        }
    }

    /// Writes something into the first of `texture`'s layers.
    @concurrent nonisolated static func touch(_ texture: any MTLTexture, _ device: any MTLDevice) async {
        guard let some = device.makeBuffer(length: pageBytes, options: .storageModePrivate),
              let commands = device.makeCommandQueue()?.makeCommandBuffer(),
              let e = commands.makeBlitCommandEncoder() else { return }
        blit(some, to: texture, layer: 0, encoder: e)
        e.endEncoding()
        await withCheckedContinuation { done in
            commands.addCompletedHandler { _ in done.resume() }
            commands.commit()
        }
    }

    /// Blits all 4 pre-encoded ASTC mips from `buffer` into `texture` slice `layer`.
    nonisolated static func blit(
        _ buffer: any MTLBuffer,
        to texture: any MTLTexture,
        layer: Int,
        encoder: any MTLBlitCommandEncoder
    ) {
        for m in Self.mips {
            encoder.copy(
                from: buffer, sourceOffset: m.offset, sourceBytesPerRow: m.bytesPerRow,
                sourceBytesPerImage: m.bytesPerImage,
                sourceSize: MTLSize(width: m.width, height: m.height, depth: 1),
                to: texture, destinationSlice: layer, destinationLevel: m.level, destinationOrigin: MTLOrigin(
                    x: 0,
                    y: 0,
                    z: 0
                )
            )
        }
    }

    nonisolated static let shaderSource = """
    struct ASTCParams { uint width, height, blocksX, mipLevel; };

    // Exact Khronos ASTC Section C.2.12 5-trit -> 8-bit byte packing LUT (verified 243/243 bijective).
    constant uchar kTritPack[243] = {
          0,   1,   2,   4,   5,   6,   8,   9,  10,  16,  17,  18,  20,  21,  22,  24,
         25,  26,   3,   7,  11,  19,  23,  27,  12,  13,  14,  32,  33,  34,  36,  37,
         38,  40,  41,  42,  48,  49,  50,  52,  53,  54,  56,  57,  58,  35,  39,  43,
         51,  55,  59,  44,  45,  46,  64,  65,  66,  68,  69,  70,  72,  73,  74,  80,
         81,  82,  84,  85,  86,  88,  89,  90,  67,  71,  75,  83,  87,  91,  76,  77,
         78, 128, 129, 130, 132, 133, 134, 136, 137, 138, 144, 145, 146, 148, 149, 150,
        152, 153, 154, 131, 135, 139, 147, 151, 155, 140, 141, 142, 160, 161, 162, 164,
        165, 166, 168, 169, 170, 176, 177, 178, 180, 181, 182, 184, 185, 186, 163, 167,
        171, 179, 183, 187, 172, 173, 174, 192, 193, 194, 196, 197, 198, 200, 201, 202,
        208, 209, 210, 212, 213, 214, 216, 217, 218, 195, 199, 203, 211, 215, 219, 204,
        205, 206,  96,  97,  98, 100, 101, 102, 104, 105, 106, 112, 113, 114, 116, 117,
        118, 120, 121, 122,  99, 103, 107, 115, 119, 123, 108, 109, 110, 224, 225, 226,
        228, 229, 230, 232, 233, 234, 240, 241, 242, 244, 245, 246, 248, 249, 250, 227,
        231, 235, 243, 247, 251, 236, 237, 238,  28,  29,  30,  60,  61,  62,  92,  93,
         94, 156, 157, 158, 188, 189, 190, 220, 221, 222,  31,  63,  95, 159, 191, 223,
        124, 125, 126
    };

    // Unquantized ASTC 6-level (range 0..5, 1 bit + trit) weights / 64.0 in ascending order,
    // and the Khronos ASTC Table C.2.17 bit+trit code for each weight (codes 0..5 decode to 0, 64, 12, 52, 25, 39).
    constant float kWeight6[6] = { 0.0, 12.0 / 64.0, 25.0 / 64.0, 39.0 / 64.0, 52.0 / 64.0, 1.0 };
    constant uint kEnc6[6] = { 0u, 2u, 4u, 5u, 3u, 1u };

    // The same for three levels, whose codes are the trits themselves.
    constant float kWeight3[3] = { 0.0, 0.5, 1.0 };

    inline uint pack5(uint q0, uint q1, uint q2, uint q3, uint q4) {
        uint t0 = q0 >> 1, t1 = q1 >> 1, t2 = q2 >> 1, t3 = q3 >> 1, t4 = q4 >> 1;
        uint T = uint(kTritPack[t0 + 3u * t1 + 9u * t2 + 27u * t3 + 81u * t4]);
        return (q0 & 1u)
             | ((T & 3u) << 1)
             | ((q1 & 1u) << 3)
             | (((T >> 2) & 3u) << 4)
             | ((q2 & 1u) << 6)
             | (((T >> 4) & 1u) << 7)
             | ((q3 & 1u) << 8)
             | (((T >> 5) & 3u) << 9)
             | ((q4 & 1u) << 11)
             | (((T >> 7) & 1u) << 12);
    }

    // The line through the 16 points `c` (only the channels of `mask`), its ends fitted once to weights of `steps` steps.
    inline void fitLine(thread const float4* c, float4 mean, float4 mask, constant float* weights, uint steps, thread float4& e0, thread float4& e1) {
        // Principal axis via symmetric covariance matrix + 3 power iterations.
        float4 s0 = float4(0), s1 = float4(0), s2 = float4(0), s3 = float4(0);
        for (int i = 0; i < 16; ++i) {
            float4 d = (c[i] - mean) * mask;
            s0 += d * d.x; s1 += d * d.y; s2 += d * d.z; s3 += d * d.w;
        }
        float4 axis = s0;
        if (s1.y > axis.x) axis = s1;
        if (s2.z > max(s0.x, s1.y)) axis = s2;
        if (s3.w > max(max(s0.x, s1.y), s2.z)) axis = s3;
        float al = length(axis);
        axis = al > 1e-6 ? axis / al : float4(0.5);
        for (int iter = 0; iter < 3; ++iter) {
            float4 next = float4(dot(s0, axis), dot(s1, axis), dot(s2, axis), dot(s3, axis));
            float nl = length(next);
            if (nl > 1e-6) axis = next / nl;
        }

        float tMin = 1e9, tMax = -1e9;
        for (int i = 0; i < 16; ++i) {
            float t = dot((c[i] - mean) * mask, axis);
            tMin = min(tMin, t);
            tMax = max(tMax, t);
        }
        e0 = clamp(mean + axis * tMin, 0.0, 1.0);
        e1 = clamp(mean + axis * tMax, 0.0, 1.0);

        // Initial weight projection + 1-step closed-form least-squares endpoint refinement.
        float4 dir = (e1 - e0) * mask;
        float denom = max(dot(dir, dir), 1e-8);
        float aa = 0, ab = 0, bb = 0;
        float4 ac = float4(0), bc = float4(0);
        for (int i = 0; i < 16; ++i) {
            float f = saturate(dot(c[i] - e0, dir) / denom);
            uint qi = min(steps, uint(floor(f * float(steps) + 0.5)));
            float w = weights[qi], iw = 1.0 - w;
            aa += iw * iw; ab += iw * w; bb += w * w;
            ac += iw * c[i]; bc += w * c[i];
        }
        float det = aa * bb - ab * ab;
        if (det > 1e-5) {
            float invDet = 1.0 / det;
            e0 = clamp((bb * ac - ab * bc) * invDet, 0.0, 1.0);
            e1 = clamp((aa * bc - ab * ac) * invDet, 0.0, 1.0);
        }
    }

    // How far a point is off: the water's share only opens and shuts the reflection, a colour is seen as it is.
    inline float offBy(float4 d) { return dot(d * d, float4(1.0, 1.0, 1.0, 0.1)); }

    // The block with two weights a point, one for the colour and one for the water's share (dual plane, alpha apart): 32 weights of 3 levels
    // (0, 32, 64 of 64: one trit each, 52 bits), which leaves 7 bits for each end's channel. Returns how far off it is.
    inline float twoPlanes(thread const float4* c, float4 mean, thread uint4& block) {
        const float4 colour = float4(1.0, 1.0, 1.0, 0.0), share = float4(0.0, 0.0, 0.0, 1.0);
        float4 c0, c1, a0, a1;
        fitLine(c, mean, colour, kWeight3, 2u, c0, c1);
        fitLine(c, mean, share, kWeight3, 2u, a0, a1);
        uint4 q0 = uint4(round(float4(c0.rgb, a0.a) * 127.0)), q1 = uint4(round(float4(c1.rgb, a1.a) * 127.0));
        uint4 u0 = (q0 << 1) | (q0 >> 6), u1 = (q1 << 1) | (q1 >> 6);
        if (u1.r + u1.g + u1.b < u0.r + u0.g + u0.b) {
            uint4 t = q0; q0 = q1; q1 = t;
            t = u0; u0 = u1; u1 = t;
        }
        float4 e0 = float4(u0) / 255.0, dir = float4(u1) / 255.0 - e0;
        float length3 = max(dot(dir.rgb, dir.rgb), 1e-8), off = 0.0;
        uint t[35];
        for (int i = 0; i < 16; ++i) {
            float4 d = c[i] - e0;
            uint w = uint(floor(saturate(dot(d.rgb, dir.rgb) / length3) * 2.0 + 0.5));
            uint a = abs(dir.a) < 1e-4 ? 0u : uint(floor(saturate(d.a / dir.a) * 2.0 + 0.5));
            off += offBy(d - dir * float4(float3(kWeight3[w]), kWeight3[a]));
            t[2 * i] = w; t[2 * i + 1] = a;
        }
        t[32] = 0u; t[33] = 0u; t[34] = 0u;
        ulong ws = 0;
        for (uint g = 0; g < 7u; ++g) {
            uint k = 5u * g;
            ws |= ulong(kTritPack[t[k] + 3u * t[k + 1u] + 9u * t[k + 2u] + 27u * t[k + 3u] + 81u * t[k + 4u]]) << (8u * g);
        }
        ulong ends = 0;
        for (uint k = 0; k < 4u; ++k) ends |= (ulong(q0[k]) | (ulong(q1[k]) << 7)) << (14u * k);
        // Header: block_mode = 0x451 (4x4, 2 planes, range 0..2), partitions = 1 (00), CEM = 12; the channel apart (alpha, 3) is right below the weights.
        ulong low = ulong(0x451u | (12u << 13)) | (ends << 17);
        block = uint4(uint(low), uint(low >> 32), uint(ends >> 47) | (3u << 10) | reverse_bits(uint(ws >> 32)), reverse_bits(uint(ws)));
        return off;
    }

    kernel void astcEncode4x4(
        texture2d<float, access::read> src [[texture(0)]],
        device uint4* dst [[buffer(0)]],
        constant ASTCParams& p [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint blocksY = (p.height + 3u) >> 2;
        if (gid.x >= p.blocksX || gid.y >= blocksY) return;

        float4 c[16];
        float4 lo = float4(1.0), hi = float4(0.0), mean = float4(0.0);
        uint baseX = gid.x << 2, baseY = gid.y << 2;
        for (uint y = 0; y < 4; ++y) {
            uint py = min(baseY + y, p.height - 1u);
            for (uint x = 0; x < 4; ++x) {
                uint px = min(baseX + x, p.width - 1u);
                float4 v = src.read(uint2(px, py), p.mipLevel);
                c[(y << 2) | x] = v;
                lo = min(lo, v);
                hi = max(hi, v);
                mean += v;
            }
        }
        mean *= 0.0625;
        uint outIdx = gid.y * p.blocksX + gid.x;

        // 1. Solid block -> 2D Void-Extent block (100% bit-exact 8-bit RGBA).
        float4 span = hi - lo;
        if (max(max(span.r, span.g), max(span.b, span.a)) < 0.001) {
            uint r = uint(clamp(round(mean.r * 255.0), 0.0, 255.0));
            uint g = uint(clamp(round(mean.g * 255.0), 0.0, 255.0));
            uint b = uint(clamp(round(mean.b * 255.0), 0.0, 255.0));
            uint a = uint(clamp(round(mean.a * 255.0), 0.0, 255.0));
            uint r16 = (r << 8) | r, g16 = (g << 8) | g, b16 = (b << 8) | b, a16 = (a << 8) | a;
            dst[outIdx] = uint4(0xFFFFFDFCu, 0xFFFFFFFFu, r16 | (g16 << 16), b16 | (a16 << 16));
            return;
        }

        // 2. One line through all four channels, 6 weight levels.
        float4 e0, e1;
        fitLine(c, mean, float4(1.0), kWeight6, 5u, e0, e1);

        // Quantize endpoints to 8-bit UNORM and ensure CEM 12 non-blue-contract order (r1+g1+b1 >= r0+g0+b0).
        uint r0 = uint(clamp(round(e0.r * 255.0), 0.0, 255.0));
        uint g0 = uint(clamp(round(e0.g * 255.0), 0.0, 255.0));
        uint b0 = uint(clamp(round(e0.b * 255.0), 0.0, 255.0));
        uint a0 = uint(clamp(round(e0.a * 255.0), 0.0, 255.0));
        uint r1 = uint(clamp(round(e1.r * 255.0), 0.0, 255.0));
        uint g1 = uint(clamp(round(e1.g * 255.0), 0.0, 255.0));
        uint b1 = uint(clamp(round(e1.b * 255.0), 0.0, 255.0));
        uint a1 = uint(clamp(round(e1.a * 255.0), 0.0, 255.0));
        if (r1 + g1 + b1 < r0 + g0 + b0) {
            uint tr = r0; r0 = r1; r1 = tr;
            uint tg = g0; g0 = g1; g1 = tg;
            uint tb = b0; b0 = b1; b1 = tb;
            uint ta = a0; a0 = a1; a1 = ta;
        }
        float4 qe0 = float4(r0, g0, b0, a0) / 255.0;
        float4 qe1 = float4(r1, g1, b1, a1) / 255.0;
        float4 qdir = qe1 - qe0;
        float qdenom = dot(qdir, qdir);
        uint q[16];
        float wq[16];
        if (qdenom < 1e-8) {
            for (int i = 0; i < 16; ++i) { q[i] = 0u; wq[i] = 0.0; }
        } else {
            for (int i = 0; i < 16; ++i) {
                float f = saturate(dot(c[i] - qe0, qdir) / qdenom);
                // Pick the exact closest of the 6 ASTC unquantized weights {0, 12, 25, 39, 52, 64}/64 and encode via kEnc6.
                uint best = 0u;
                float bestErr = abs(f - kWeight6[0]);
                for (uint k = 1u; k < 6u; ++k) {
                    float err = abs(f - kWeight6[k]);
                    if (err < bestErr) { bestErr = err; best = k; }
                }
                q[i] = kEnc6[best];
                wq[i] = kWeight6[best];
            }
        }

        // 3. The water's edge in it: colour and share apart, where that is nearer.
        if (span.a >= 0.001) {
            float off = 0.0;
            for (int i = 0; i < 16; ++i) off += offBy(c[i] - qe0 - qdir * wq[i]);
            uint4 apart;
            if (twoPlanes(c, mean, apart) < off) {
                dst[outIdx] = apart;
                return;
            }
        }

        // Pack 42-bit weight stream: 3 × 13-bit 5-element blocks + 1 × 3-bit 16th element.
        ulong b0w = ulong(pack5(q[0], q[1], q[2], q[3], q[4]));
        ulong b1w = ulong(pack5(q[5], q[6], q[7], q[8], q[9]));
        ulong b2w = ulong(pack5(q[10], q[11], q[12], q[13], q[14]));
        ulong b3w = ulong(q[15]);
        ulong ws = b0w | (b1w << 13) | (b2w << 26) | (b3w << 39);

        // Header: block_mode = 0x043 (4x4, 1-plane, range 0..5), partitions = 1 (00), CEM = 12 (LDR RGBA Direct).
        uint hdr = 0x043u | (12u << 13);
        uint ep0 = r0 | (r1 << 8) | (g0 << 16) | (g1 << 24);
        uint ep1 = b0 | (b1 << 8) | (a0 << 16) | (a1 << 24);
        uint w0 = hdr | (ep0 << 17);
        uint w1 = (ep0 >> 15) | (ep1 << 17);
        uint w2 = (ep1 >> 15) | reverse_bits(uint(ws >> 32));
        uint w3 = reverse_bits(uint(ws & ulong(0xFFFFFFFFu)));
        dst[outIdx] = uint4(w0, w1, w2, w3);
    }
    """
}
