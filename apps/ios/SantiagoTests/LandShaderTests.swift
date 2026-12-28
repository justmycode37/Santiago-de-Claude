// LOGIC_TEST
import Metal
import simd
import Testing
@testable import Santiago

/// What the land's shader makes of steep places close by: a wall of 20 m whose smoothed slope is still that of the flat land beside it, 100 m from the eye, and pictures of the ground to lay over it.
@MainActor @Suite(.enabled(
    if: MTLCreateSystemDefaultDevice() != nil,
    "there is no graphics chip"
)) struct LandShaderTests {
    private static let pixels = 64, plain = SIMD4<Float>(0.93, 0.93, 0.93, 0), water = SIMD4<Float>(0.55, 0.75, 0.9, 1),
                       black = SIMD4<Float>(
                           0,
                           0,
                           0,
                           0
                       ), night = SIMD4<Float>(0.08, 0.08, 0.08, 0)

    /// - Parameters:
    ///   - line: across the wall's foot on the map, half a metre wide, along its whole length
    ///   - lean: the smoothed slope
    ///   - masonry: whether it is a quay's face
    ///   - part: how much of a wall its points are said to be a part of (`LandMesh.Point.wall`); all of one where it is steep, if nothing is said
    /// - Returns: the colours, from the top to the bottom, in the middle of the picture
    private func draw(
        ground: SIMD4<Float>,
        line: SIMD4<Float>? = nil,
        steep: Bool = true,
        lean: SIMD2<Int8> = .zero,
        part: Int? = nil,
        skirt: Bool = false,
        dark: Bool = false,
        satellite: Bool = false,
        high: Float = 500,
        masonry: Bool = false
    ) async throws -> [SIMD3<Float>] {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)), device = gpu.device,
            library = try await gpu.library(GroundShader.source + LandShader.source)
        let d = MTLRenderPipelineDescriptor()
        (d.vertexFunction, d.fragmentFunction) = (
            library.makeFunction(name: "landVertex"),
            library.makeFunction(name: "landFragment")
        )
        d.colorAttachments[0].pixelFormat = .rgba32Float
        let state = try await device.makeRenderPipelineState(descriptor: d),
            queue = try #require(device.makeCommandQueue()), c = try #require(queue.makeCommandBuffer())

        // The picture of the ground: one page, 64 m wide, its middle in the wall.
        let side = 256, page = MTLTextureDescriptor()
        (page.textureType, page.pixelFormat, page.width, page.height, page.mipmapLevelCount, page.usage) = (
            .type2DArray,
            .rgba8Unorm,
            side,
            side,
            9,
            .shaderRead
        )
        let pages = try #require(device.makeTexture(descriptor: page))
        var texels: [SIMD4<UInt8>] = []
        for y in 0 ..< side {
            let v: SIMD4<Float> = (y == side / 2 || y == side / 2 - 1 ? line ?? ground : ground) * 255
            texels += [SIMD4<UInt8>](
                repeating: SIMD4<UInt8>(UInt8(v.x), UInt8(v.y), UInt8(v.z), UInt8(v.w)),
                count: side
            )
        }
        pages.replace(
            region: MTLRegionMake2D(0, 0, side, side),
            mipmapLevel: 0,
            slice: 0,
            withBytes: texels,
            bytesPerRow: side * 4,
            bytesPerImage: 0
        )
        let smaller = try #require(c.makeBlitCommandEncoder())
        smaller.generateMipmaps(for: pages)
        smaller.endEncoding()
        let head = MemoryLayout<GroundShader.Head>.stride, level = MemoryLayout<GroundShader.Level>.stride,
            table = head + GroundPages.levels * level
        let g = try #require(device.makeBuffer(
            length: table + GroundPages.levels * GroundPages.window * GroundPages.window * 4,
            options: .storageModeShared
        )), at = g.contents()
        at.initializeMemory(as: UInt8.self, repeating: 0, count: g.length)
        at.storeBytes(
            of: GroundShader.Head(plain: dark ? Self.night : Self.plain, near: 100, finest: 0, high: high, ends: SIMD4(
                -1e6,
                -1e6,
                1e6,
                1e6
            )),
            as: GroundShader.Head.self
        )
        (at + head).storeBytes(
            of: GroundShader.Level(eye: SIMD2(0.5, 0.5 + 100.5 / 64), scale: 1 / 64),
            as: GroundShader.Level.self
        )
        (at + table).storeBytes(of: UInt32(255 << 16 | GroundPages.first << 8 | 1), as: UInt32.self)

        // The land: 32 m wide, 20 m high within one metre, or 20 m of flat land.
        var w = WorldUniforms(), place = LandPlace()
        place.place = steep ? SIMD4<Float>(-16, 101, 32, 1) : SIMD4<Float>(-16, 110.5, 32, 20)
        place.heights = steep ? SIMD4<Float>(-25, 20, 1, 0) : SIMD4<Float>(-15, 0, 1, 0)
        place.morph = SIMD4<Float>(1e5, 1, 1, 0)
        place.cut = SIMD4<Float>(-1, 0, 0, 0)
        let across = SIMD4<Float>(0.0625, 0, 0, 0), up = steep ? SIMD4<Float>(0, 0, 0.1, 1.5) : SIMD4<Float>(
            0,
            0.1,
            0,
            -10.05
        )
        w.clip = simd_float4x4(rows: [across, up, SIMD4<Float>(0, 0, 0, 0.5), SIMD4<Float>(0, 0, 0, 1)])
        w.sun = SIMD4<Float>(simd_normalize(SIMD3<Float>(-0.4, -0.5, 0.8)), 0.3)
        w.sky = SIMD4<Float>(0.9, 0.93, 0.97, 1)
        w.haze = SIMD4<Float>(0.9, 0.9, 0.9, 1e6)
        (w.rise, w.dark, w.satellite, w.pixels) = (
            1,
            dark ? 1 : 0,
            satellite ? 1 : 0,
            SIMD2(repeating: Float(Self.pixels))
        )
        let corners: [LandVertex] = (0 ..< 4).map { i in
            let x: UInt16 = i & 1 == 0 ? 0 : 32767, y: UInt16 = i < 2 ? 0 : 32767, way = LandMesh.Point.lean(
                SIMD2<Float>(lean) / 127,
                wall: part ?? (steep ? 3 : 0)
            )
            return LandVertex(
                x: skirt ? x | 0x8000 : x,
                y: masonry ? y | LandVertex.masonry : y,
                h: i < 2 ? 65535 : 0,
                lean: way,
                step: 0,
                leanAbove: way
            )
        }

        let to = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: Self.pixels,
            height: Self.pixels,
            mipmapped: false
        ), pass = MTLRenderPassDescriptor()
        (to.usage, to.storageMode) = (.renderTarget, .shared)
        let picture = try #require(device.makeTexture(descriptor: to))
        pass.colorAttachments[0].texture = picture
        (
            pass.colorAttachments[0].loadAction,
            pass.colorAttachments[0].storeAction,
            pass.colorAttachments[0].clearColor
        ) = (.clear, .store, MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1))
        let e = try #require(c.makeRenderCommandEncoder(descriptor: pass))
        e.setRenderPipelineState(state)
        e.setVertexBytes(&w, length: MemoryLayout<WorldUniforms>.stride, index: 0)
        e.setVertexBytes(&place, length: MemoryLayout<LandPlace>.stride, index: 2)
        e.setVertexBytes(corners, length: corners.count * MemoryLayout<LandVertex>.stride, index: 3)
        e.setFragmentBytes(&w, length: MemoryLayout<WorldUniforms>.stride, index: 0)
        e.setFragmentBuffer(g, offset: 0, index: 1)
        e.setFragmentTexture(pages, index: 0)
        e.setFragmentTexture(FlatSight(gpu).texture, index: 1)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        #expect(c.error == nil)
        var out = [SIMD4<Float>](repeating: .zero, count: Self.pixels)
        picture.getBytes(
            &out,
            bytesPerRow: 16,
            from: MTLRegionMake2D(Self.pixels / 2, 0, 1, Self.pixels),
            mipmapLevel: 0
        )
        return out.map { SIMD3($0.x, $0.y, $0.z) }
    }

    /// The most a line on the map changes anywhere.
    private func shows(
        steep: Bool = true,
        part: Int? = nil,
        skirt: Bool = false,
        dark: Bool = false,
        satellite: Bool = false
    ) async throws -> Float {
        let line = dark ? SIMD4<Float>(1, 1, 1, 0) : Self.black, ground = dark ? Self.night : Self.plain
        let a = try await draw(
            ground: ground,
            steep: steep,
            part: part,
            skirt: skirt,
            dark: dark,
            satellite: satellite
        ),
            b = try await draw(
                ground: ground,
                line: line,
                steep: steep,
                part: part,
                skirt: skirt,
                dark: dark,
                satellite: satellite
            )
        return zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max()!
    }

    /// The picture is from above: a kerb at a wall's edge would be a stripe from the top to the foot. A tile's skirt is no wall, and a photograph stays as it is.
    @Test(arguments: [false, true]) func aLineDoesNotRunDownAWall(dark: Bool) async throws {
        #expect(try await shows(dark: dark) < 0.03)
        #expect(try await shows(steep: false, dark: dark) > 0.3)
        #expect(try await shows(skirt: true, dark: dark) > 0.3)
        #expect(try await shows(satellite: true) > 0.3)
    }

    /// A steep triangle in the street, at a wall's ragged upper edge, stays street, and so does what is flat beside a wall. A ledge in the middle of one is wall.
    @Test(arguments: [false, true]) func aStreetGoesUpToTheWall(dark: Bool) async throws {
        #expect(try await shows(part: 0, dark: dark) > 0.3)
        #expect(try await shows(steep: false, part: 2, dark: dark) > 0.3)
        #expect(try await shows(steep: false, part: 3, dark: dark) < 0.03)
    }

    /// A weir and a waterfall are as steep as a wall, and have the colour of the water beside them; also a fall so long that its smoothed slope is steep, too, and looks to the sun.
    @Test(arguments: [false, true]) func aWeirStaysWater(dark: Bool) async throws {
        let water = dark ? SIMD4<Float>(0.1, 0.16, 0.2, 1) : Self.water
        let weir = try await draw(ground: water, dark: dark), river = try await draw(
            ground: water,
            steep: false,
            dark: dark
        ), wall = try await draw(ground: Self.plain, dark: dark)
        let fall = try await draw(ground: water, lean: SIMD2(-55, -69), dark: dark)
        for i in stride(from: 4, to: Self.pixels - 4, by: 8) {
            #expect(
                simd_reduce_max(simd_abs(weir[i] - river[i])) < 0.06 && weir[i].z - weir[i].x > 0.05,
                "\(weir[i]) \(river[i])"
            )
            #expect(simd_reduce_max(simd_abs(fall[i] - weir[i])) < 0.02, "\(fall[i]) \(weir[i])")
            #expect(abs(wall[i].z - wall[i].x) < 0.02)
        }
    }

    /// In the dark a cliff close by is lighter than the plain would be there, and its strokes are to be seen.
    @Test func aCliffInTheDarkIsNoBlackHole() async throws {
        var tones: [Float] = []
        for high in stride(from: Float(500), to: 640, by: 20) { tones += try await draw(
            ground: Self.night,
            lean: SIMD2(76, 95),
            dark: true,
            high: high
        ).map(\.x) }
        // (with the plain's own tone it is 0.146, with strokes that only multiply it they differ by 0.016)
        #expect(tones.min()! > 0.16 && tones.max()! - tones.min()! > 0.019, "\(tones.min()!) \(tones.max()!)")
    }

    /// The strokes say "rock": a cliff has them, and a quay, which is masonry, is one calm tone.
    @Test(arguments: [false, true]) func aQuayHasNoStrokes(dark: Bool) async throws {
        func spread(masonry: Bool) async throws -> Float {
            var tones: [Float] = []
            for high in stride(from: Float(500), to: 640, by: 20) { tones += try await draw(
                ground: dark ? Self.night : Self.plain,
                lean: SIMD2(76, 95),
                dark: dark,
                high: high,
                masonry: masonry
            ).map(\.x) }
            return tones.max()! - tones.min()!
        }
        let quay = try await spread(masonry: true), cliff = try await spread(masonry: false)
        #expect(quay < 0.004 && cliff > 0.015, "\(quay) \(cliff)")
    }
}
