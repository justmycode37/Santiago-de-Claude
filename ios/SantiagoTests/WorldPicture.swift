// LOGIC_TEST
import CoreGraphics
import CoreLocation
#if os(macOS)
import Darwin
#endif
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers
@testable import Santiago

/// Draws the world without a map, into a picture, as the map's layer does: for the tests and for looking at it on the Mac.
@MainActor final class WorldPicture {
    struct FrameStats {
        var prepare: Double, encode: Double, gpu: Double
        var instructions: UInt64
        var draws: Int, triangles: Int
        var partPrepare: [Double], partEncode: [Double]
        var error: (any Error)?
    }

    let renderer: WorldRenderer, size: CGSize, scale: Int
    private let queue: any MTLCommandQueue, picture: any MTLTexture, depth: any MTLTexture

    init?(size: CGSize = CGSize(width: 402, height: 874), scale: Int = 2, feed: TileFeed, _ parts: (WorldRenderer) -> Void) async {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let r = WorldRenderer(device: device, feed: feed) else { return nil }
        func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width) * scale, height: Int(size.height) * scale, mipmapped: false)
            (d.usage, d.storageMode) = (.renderTarget, mode)
            return device.makeTexture(descriptor: d)
        }
        guard let p = texture(.bgra8Unorm, .shared), let z = texture(.depth32Float_stencil8, .private) else { return nil }
        (renderer, self.size, self.scale, self.queue, picture, depth) = (r, size, scale, queue, p, z)
        r.fades = false
        r.keepsUp = false
        #if !WORLD_OLD
        r.measureThreadCPU = true
        #endif
        parts(r)
        for _ in 0..<2000 where !r.isBuilt { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @inline(__always) static func threadSeconds() -> Double {
        #if os(macOS)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) * 1e-9
        #else
        return 0
        #endif
    }

    static func processInstructions() -> UInt64 {
        #if os(macOS)
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return ok == 0 ? info.ri_instructions : 0
        #else
        return 0
        #endif
    }

    func camera(_ lat: Double, _ lon: Double, _ zoom: Double, _ pitch: Double, _ bearing: Double = 0) -> MapCamera {
        MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom, pitch: pitch, bearing: bearing, size: size)
    }

    /// One frame. - Returns: seconds of the graphics chip, and the error of the frame
    @discardableResult func draw(_ camera: MapCamera) async -> (gpu: Double, error: (any Error)?) {
        let s = await drawMeasured(camera, due: 1 / 60)
        return (s.gpu, s.error)
    }

    /// One frame with CPU (`prepare`, `encode`), GPU, instruction, draw call and triangle counts.
    func drawMeasured(_ camera: MapCamera, due: Double = 1 / 120) async -> FrameStats {
        guard let c = queue.makeCommandBuffer() else {
            return FrameStats(prepare: 0, encode: 0, gpu: 0, instructions: 0, draws: 0, triangles: 0, partPrepare: [], partEncode: [], error: nil)
        }
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = picture
        d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1)
        (d.depthAttachment.texture, d.stencilAttachment.texture) = (depth, depth)

        let instr0 = Self.processInstructions()
        let c0 = Self.threadSeconds()
        renderer.prepare(camera, c, pixels: SIMD2(picture.width, picture.height), due: due)
        let cMid = Self.threadSeconds()
        if let e = c.makeRenderCommandEncoder(descriptor: d) { renderer.compose(e); e.endEncoding() }
        let c1 = Self.threadSeconds()
        let instr1 = Self.processInstructions()
        #if WORLD_OLD
        let prep = cMid - c0
        let enc = c1 - cMid
        let draws = renderer.context.calls + (renderer.blend > 0 ? 1 : 0)
        let tris = renderer.context.triangles
        let pp: [Double] = [], pe: [Double] = []
        #else
        let prep = renderer.measureThreadCPU ? renderer.threadPrepare : renderer.cpuPrepare
        let enc = renderer.measureThreadCPU ? (renderer.threadEncode + renderer.threadCompose) : (renderer.cpuEncode + renderer.cpuCompose)
        let draws = renderer.context.draws, tris = renderer.context.triangles
        let pp = renderer.profileParts ? renderer.partPrepare : []
        let pe = renderer.profileParts ? renderer.partEncode : []
        #endif
        _ = (c0, cMid, c1)

        await withCheckedContinuation { done in
            c.addCompletedHandler { _ in done.resume() }
            c.commit()
        }
        return FrameStats(prepare: prep, encode: enc, gpu: c.gpuEndTime - c.gpuStartTime, instructions: instr1 >= instr0 ? instr1 - instr0 : 0,
                          draws: draws, triangles: tris, partPrepare: pp, partEncode: pe, error: c.error)
    }

    /// Red, green, blue, 0…1, at a point of the screen.
    func colour(_ p: CGPoint) -> SIMD3<Double> {
        var v = [UInt8](repeating: 0, count: 4)
        let x = min(picture.width - 1, max(0, Int(p.x) * scale)), y = min(picture.height - 1, max(0, Int(p.y) * scale))
        picture.getBytes(&v, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD3(Double(v[2]), Double(v[1]), Double(v[0])) / 255
    }

    func pixels() -> [UInt8] {
        let row = picture.width * 4
        var v = [UInt8](repeating: 0, count: row * picture.height)
        picture.getBytes(&v, bytesPerRow: row, from: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0)
        return v
    }

    func write(_ path: String) {
        let row = picture.width * 4
        var v = pixels()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let g = CGContext(data: &v, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
              let image = g.makeImage(), let to = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(to, image, nil)
        CGImageDestinationFinalize(to)
    }

    static func readPNG(_ path: String) -> (width: Int, height: Int, bgra: [UInt8])? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height, row = w * 4
        var v = [UInt8](repeating: 0, count: row * h)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let g = CGContext(data: &v, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
        g.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, v)
    }

    /// Mean / p95 / p99 / max channel-averaged absolute RGB difference (0…255) and share of pixels differing by > 5.
    static func diff(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, p95: Double, p99: Double, max: Int, over5: Double) {
        let n = min(a.count, b.count) / 4
        guard n > 0 else { return (0, 0, 0, 0, 0) }
        var hist = [Int](repeating: 0, count: 256), sum = 0.0, maxD = 0, over5 = 0
        for i in 0..<n {
            let o = i * 4
            let db = abs(Int(a[o]) - Int(b[o])), dg = abs(Int(a[o + 1]) - Int(b[o + 1])), dr = abs(Int(a[o + 2]) - Int(b[o + 2]))
            let d = max(db, dg, dr)
            sum += Double(db + dg + dr) / 3.0
            hist[d] += 1
            if d > maxD { maxD = d }
            if d > 5 { over5 += 1 }
        }
        func pct(_ p: Double) -> Double {
            let target = Int(Double(n) * p)
            var acc = 0
            for v in 0..<256 { acc += hist[v]; if acc > target { return Double(v) } }
            return 255
        }
        return (sum / Double(n), pct(0.95), pct(0.99), maxD, Double(over5) / Double(n) * 100)
    }
}
