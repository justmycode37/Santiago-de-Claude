// Draws vehicles as the app does, with the app's own shaders, without the app: `look.py` compiles and calls it.
// Reads a job (JSON) from the file it is given; writes a picture.
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

struct Job: Decodable {
    struct Coach: Decodable { let file: String, name: String, turned: Bool, joined: Bool, x: Float, y: Float, z: Float?,
                                  rise: Float?
    }
    /// `box`: x, y, width, height in the picture. `span`: metres its height shows round `at` when `flat`; else degrees. `level`: 0 near, 1 middle, 2 box, below 0: as the app has it
    struct View: Decodable { let box: [Int], eye: [Float], at: [Float], degrees: Float, dark: Bool, level: Int }
    let folder: String, coaches: [Coach], views: [View], width: Int, height: Int, out: String, cabRear: Bool
}
struct Coach { var rear = SIMD4<Float>(), front = SIMD4<Float>(), colour: UInt32 = 0, flags: UInt32 = 0,
                   before: Float = 0.1, link: Float = 0, doors = SIMD4<Float>(repeating: -1)
}
struct Car { var faces = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>()),
                 size = SIMD4<Float>(), join = SIMD4<Float>(), turns = SIMD4<Float>(), page: Float = 0,
                 born: Float = -10, turnsAt: Float = 0, a: Float = 0
}
struct Placed { var offset: SIMD3<Float>, scale: Float = 1, rise: Float = 1, a: Float = 0, b: Float = 0, c: Float = 0 }

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1)
}

@main struct Look {
    static func main() throws {
        let job = try JSONDecoder().decode(
            Job.self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        )
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { fail("no graphics chip") }
        let ground = """
        struct G { float4 at [[position]]; float3 p; float2 g; };
        vertex G groundVertex(uint v [[vertex_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]]) { float2 s = float2(v & 1 ? 1 : -1, v & 2 ? 1 : -1) * 9000; G o; o.p = float3(s, 0) + t.offset; o.g = s; o.at = clipOf(w, o.p); return o; }
        fragment float4 groundFragment(G in [[stage_in]], constant World& w [[buffer(0)]]) { float3 c = w.dark > 0 ? float3(0.145, 0.15, 0.155) : float3(0.925, 0.93, 0.935); return float4(c, 1); }
        """
        // (all pages in one piece here, however many)
        func vehicles(_ s: String) -> String {
            WorldShaders.common + s.replacingOccurrences(
                of: "kLayers = \(VehicleModel.layers);",
                with: "kLayers = 2048;"
            )
        }
        let lm = try device.makeLibrary(source: vehicles(ModelShader.source), options: nil),
            lb = try device.makeLibrary(
                source: vehicles(TrafficShader.source),
                options: nil
            ), lg = try device.makeLibrary(source: WorldShaders.common + ground, options: nil)
        func pipe(_ l: MTLLibrary, _ v: String, _ f: String, _ blends: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor(); d.vertexFunction = l.makeFunction(name: v); d.fragmentFunction = l
                .makeFunction(name: f); d.rasterSampleCount = 4; d.depthAttachmentPixelFormat = .depth32Float
            let c = d.colorAttachments[0]!; c.pixelFormat = .bgra8Unorm; c.isBlendingEnabled = blends; (
                c.sourceRGBBlendFactor,
                c.destinationRGBBlendFactor,
                c.sourceAlphaBlendFactor,
                c.destinationAlphaBlendFactor
            ) = (.one, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
            return try device.makeRenderPipelineState(descriptor: d)
        }
        let bodies = try pipe(lm, "modelVertex", "modelFragment"), shades = try pipe(
            lm,
            "shadeVertex",
            "shadeFragment",
            true
        ), boxes = try pipe(lb, "coachVertex", "coachFragment"), floor = try pipe(lg, "groundVertex", "groundFragment")

        // The cars, their pages and shapes.
        var models: [String: (model: VehicleModel, first: Int)] = [:], pages: [[UInt8]] = [], levels: [[Int]] = [],
            cars: [Car] = [], number: [String: Int] = [:], shapes: [[(
                MTLBuffer,
                Int,
                Int
            )]] = []
        for c in job.coaches where models[c.file] == nil {
            let m: VehicleModel
            do { m = try VehicleModel(Data(contentsOf: URL(fileURLWithPath: "\(job.folder)/\(c.file).svm"))) } catch {
                fail("\(c.file): \(error)")
            }
            let first = pages.count; models[c.file] = (m, first)
            let both = try m.levels()
            for i in m.head.pages.indices { pages.append(try m.page(i)); levels.append(m.head.pages[i].levels) }
            for (i, k) in m.head.cars.enumerated() {
                func four(_ a: [Float]?) -> SIMD4<Float> {
                    a.map { SIMD4($0[0], $0[1], $0[2], $0[3]) } ?? .zero
                }
                let f = k.faces
                number["\(c.file)/\(k.name)"] = cars.count
                cars.append(Car(
                    faces: (four(f.side), four(f.left ?? f.side), four(f.front), four(f.rear), four(f.roof)),
                    size: SIMD4(k.length, k.width, k.height, k.floor),
                    join: SIMD4(k.join[0], k.join[1], k.join[2], k.lean),
                    turns: SIMD4(k.turns.map { $0.x + Array(repeating: 0, count: 4 - $0.x.count) } ?? [0, 0, 0, 0]),
                    page: Float(first + k.page),
                    turnsAt: k.turns?.z ?? 0
                ))
                shapes.append((0 ..< 2).map { l in let raw = both[i][l]; return (
                    device.makeBuffer(bytes: raw, length: raw.count)!,
                    k.lods[l].corners * 16,
                    k.lods[l].numbers
                ) })
            }
        }
        let td = MTLTextureDescriptor(); (td.textureType, td.pixelFormat, td.usage, td.storageMode) = (
            .type2DArray,
            .astc_6x6_ldr,
            .shaderRead,
            .shared
        ); (td.width, td.height, td.arrayLength, td.mipmapLevelCount) = (1024, 1024, pages.count, 8)
        let texture = device.makeTexture(descriptor: td)!
        for (s, p) in pages.enumerated() {
            var at = 0
            for (l, n) in levels[s].enumerated() { let side = 1024 >> l; p.withUnsafeBytes { texture.replace(
                region: MTLRegionMake2D(0, 0, side, side),
                mipmapLevel: l,
                slice: s,
                withBytes: $0.baseAddress! + at,
                bytesPerRow: (side + 5) / 6 * 16,
                bytesPerImage: n
            ) }; at += n }
        }

        var coaches: [Coach] = [], ofCar: [Int] = []
        for (i, c) in job.coaches.enumerated() {
            guard let n = number["\(c.file)/\(c.name)"] else { fail("no car \(c.file)/\(c.name)") }
            let k = cars[n]
            let z = c.z ?? 0, rise = c.rise ?? 0, run = k.size.x / (1 + rise * rise).squareRoot()
            var o = Coach(
                rear: SIMD4(c.x, c.y, z, k.size.y),
                front: SIMD4(c.x + run, c.y, z + run * rise, k.size.z),
                colour: 0xffe3000f,
                flags: UInt32(n + 1) << 16 | 0xff00 | (c.turned ? 32 : 0)
            )
            let next = i + 1 < job.coaches.count && job.coaches[i + 1].y == c.y ? job.coaches[i + 1] : nil,
                before = i > 0 && job.coaches[i - 1].y == c.y
            if let next { o.link = c.joined ? next.x - c.x - run : 0 } else { o.flags |= 1 }
            if !before { o.flags |= job.cabRear ? 130 : 128 }
            coaches.append(o); ofCar.append(n)
        }
        let real = coaches.count
        for i in 0 ..< real where coaches[i].link > 0 {
            let a = coaches[i], b = coaches[i + 1], p = cars[ofCar[i]].join, q = cars[ofCar[i + 1]].join, low = max(
                p.y,
                q.y
            ), high = min(p.z, q.z), wide = min(p.x, q.x)
            guard wide > 0, high > low else { continue }
            coaches.append(Coach(
                rear: SIMD4(a.front.x - 0.3, a.front.y, a.front.z + low, wide),
                front: SIMD4(b.rear.x + 0.3, a.front.y, b.rear.z + low, high - low),
                colour: a.colour,
                flags: a.flags & 0xffff0000 | 0xff00 | 64
            ))
        }
        let coachBuffer = device.makeBuffer(bytes: coaches, length: coaches.count * MemoryLayout<Coach>.stride)!,
            carBuffer = device.makeBuffer(
                bytes: cars,
                length: cars.count * MemoryLayout<Car>.stride
            )!
        precondition(MemoryLayout<Coach>.stride == 64 && MemoryLayout<Car>.stride == 144)

        func target(_ f: MTLPixelFormat, _ samples: Int,
                    _ m: MTLStorageMode) -> MTLTexture
        {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: f,
                width: job.width,
                height: job.height,
                mipmapped: false
            ); d.usage = .renderTarget; d
                .storageMode = m; if samples >
                1 { d.textureType = .type2DMultisample; d.sampleCount = samples }; return device
                .makeTexture(descriptor: d)!
        }
        let picture = target(.bgra8Unorm, 1, .shared), many = target(.bgra8Unorm, 4, .private), depth = target(
            .depth32Float,
            4,
            .private
        )
        func state(_ c: MTLCompareFunction,
                   _ w: Bool) -> MTLDepthStencilState
        {
            let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = c; d
                .isDepthWriteEnabled = w; return device.makeDepthStencilState(descriptor: d)!
        }
        let nearest = state(.greaterEqual, true), tested = state(.greaterEqual, false)
        let commands = queue.makeCommandBuffer()!, pass = MTLRenderPassDescriptor(), a = pass.colorAttachments[0]!
        (a.texture, a.resolveTexture, a.loadAction, a.storeAction, a.clearColor) = (
            many,
            picture,
            .clear,
            .multisampleResolve,
            MTLClearColor(red: 0.90, green: 0.92, blue: 0.935, alpha: 1)
        )
        (pass.depthAttachment.texture, pass.depthAttachment.loadAction, pass.depthAttachment.clearDepth) = (
            depth,
            .clear,
            0
        )
        let e = commands.makeRenderCommandEncoder(descriptor: pass)!
        for v in job.views {
            let eye = SIMD3(v.eye[0], v.eye[1], v.eye[2]), at = SIMD3(v.at[0], v.at[1], v.at[2]),
                w = simd_normalize(at - eye), away = simd_distance(
                    at,
                    eye
                )
            var r = simd_cross(w, SIMD3<Float>(0, 0, 1)); r = simd_length(r) < 1e-3 ? SIMD3(1, 0, 0) : simd_normalize(r)
            let up = simd_cross(r, w), f = 1 / tan(v.degrees * .pi / 360), box = v.box
            var u = WorldUniforms()
            u.clip = simd_float4x4(rows: [
                SIMD4(r * f * Float(box[3]) / Float(box[2]), 0),
                SIMD4(up * f, 0),
                SIMD4(0, 0, 0, 0.05),
                SIMD4(w, 0)
            ])
            let sun = simd_normalize(SIMD3<Float>(-0.45, 0.54, 0.95)), side = r * SIMD3(1, 1, 0)
            // (the light from the left and behind the camera, as on a map that is turned to the north)
            let north = simd_normalize(SIMD3(-side.y, side.x, 0))
            u.sun = SIMD4(
                simd_normalize(simd_normalize(side) * sun.x + north * (abs(w.z) > 0.97 ? sun.y : -0.2) + SIMD3(
                    0,
                    0,
                    sun.z
                )),
                v.dark ? 0.44 : 0.29
            )
            u.sky = v.dark ? SIMD4(0.08, 0.08, 0.08, 1) : SIMD4(0.914, 0.937, 0.953, 1); u.haze = v.dark ? SIMD4(
                0.086,
                0.09,
                0.09,
                30000
            ) : SIMD4(0.93, 0.945, 0.953, 38000)
            u.pixels = SIMD2(Float(box[2]), Float(box[3])); u.time = 100; u.dark = v.dark ? 1 : 0; u.rise = 1; u
                .focal = f * Float(box[3]) / 2; u.shade = 0.2
            var place = Placed(offset: -eye)
            e.setViewport(MTLViewport(
                originX: Double(box[0]),
                originY: Double(box[1]),
                width: Double(box[2]),
                height: Double(box[3]),
                znear: 0,
                zfar: 1
            )); e.setScissorRect(MTLScissorRect(x: box[0], y: box[1], width: box[2], height: box[3]))
            e.setFrontFacing(.counterClockwise); e.setVertexBytes(
                &u,
                length: MemoryLayout<WorldUniforms>.stride,
                index: 0
            ); e.setFragmentBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 0); e.setVertexBytes(
                &place,
                length: MemoryLayout<Placed>.stride,
                index: 2
            )
            e.setCullMode(.none); e.setDepthStencilState(nearest); e.setRenderPipelineState(floor); e.drawPrimitives(
                type: .triangleStrip,
                vertexStart: 0,
                vertexCount: 4
            )
            e.setVertexBuffer(coachBuffer, offset: 0, index: 3); e.setVertexBuffer(carBuffer, offset: 0, index: 5); e
                .setFragmentBuffer(
                    carBuffer,
                    offset: 0,
                    index: 5
                ); for i in 0 ..< VehicleModel.pieces { e.setFragmentTexture(texture, index: 4 + i) }
            var shaded = (0 ..< real).map(UInt16.init); e.setVertexBytes(&shaded, length: shaded.count * 2, index: 6); e
                .setDepthStencilState(tested); e.setRenderPipelineState(shades); e.drawPrimitives(
                    type: .triangleStrip,
                    vertexStart: 0,
                    vertexCount: 4,
                    instanceCount: real
                )
            e.setDepthStencilState(nearest); e.setCullMode(.back)
            let near = u.focal / max(1, away), level = v.level >= 0 ? v.level : near > 17 ? 0 : near > 4.5 ? 1 : 2
            var round = UInt32(TrafficShader.round), plain = (real ..< coaches.count).map { UInt16($0) }
            if level ==
                2
            {
                plain = (0 ..< real)
                    .map(UInt16.init); round = UInt32(near > 12 ? TrafficShader.round : TrafficShader.rough)
            }
            if !plain
                .isEmpty
            {
                e.setRenderPipelineState(boxes); e.setVertexBytes(&round, length: 4, index: 8); e.setVertexBytes(
                    &plain,
                    length: plain.count * 2,
                    index: 6
                ); e.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 3 * TrafficShader.triangles(Int(round)),
                    instanceCount: plain.count
                )
            }
            guard level < 2 else { continue }
            e.setRenderPipelineState(bodies)
            for i in 0 ..< real { var n = UInt16(i); let s = shapes[ofCar[i]][level]; e.setVertexBytes(
                &n,
                length: 2,
                index: 6
            ); e.setVertexBuffer(s.0, offset: 0, index: 4); e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: s.2,
                indexType: .uint16,
                indexBuffer: s.0,
                indexBufferOffset: s.1
            ) }
        }
        e.endEncoding(); commands.commit(); commands.waitUntilCompleted()
        if let error = commands.error { fail("\(error)") }
        var bytes = [UInt8](repeating: 0, count: job.width * job.height * 4)
        picture.getBytes(
            &bytes,
            bytesPerRow: job.width * 4,
            from: MTLRegionMake2D(0, 0, job.width, job.height),
            mipmapLevel: 0
        )
        let image = CGImage(
            width: job.width,
            height: job.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: job.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        let out = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: job.out) as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        )!
        CGImageDestinationAddImage(out, image, nil); CGImageDestinationFinalize(out)
    }
}
