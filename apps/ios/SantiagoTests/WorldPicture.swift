// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import Metal
import simd
import Testing
import UniformTypeIdentifiers
@testable import Santiago

extension Trait where Self == ConditionTrait {
    nonisolated static var requiresMetal: Self {
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")
    }
}

nonisolated extension MapCamera {
    static func phone(middle: CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double) -> Self {
        MapCamera(middle: middle, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874))
    }
}

extension WorldGPU {
    /// Each test gets a fresh arena and ring, even when several run on the same device.
    @MainActor static func forTest() throws -> WorldGPU {
        let device = try #require(MTLCreateSystemDefaultDevice())
        return try #require(WorldGPU(device))
    }
}

/// Draws the world without a map, into a picture, as the map's layer does: for the tests and for looking at it on the Mac.
@MainActor final class WorldPicture {
    let renderer: WorldRenderer, size: CGSize, scale: Int
    /// Draws the flat map, before the world is put over it; and whether all of its tiles are there.
    var flat: ((any MTLRenderCommandEncoder, MapCamera) -> Void)?, flatIsWhole = true
    /// Which ground it shows, when it is not the one that is wanted (`WorldLook.ground`).
    var flatGround: Int?
    let queue: any MTLCommandQueue, picture: any MTLTexture
    private let depth: any MTLTexture

    init?(
        size: CGSize = CGSize(width: 402, height: 874),
        scale: Int = 2,
        feed: TileFeed,
        _ parts: (WorldRenderer) -> Void
    ) async {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let r = WorldRenderer(
            device: device,
            feed: feed
        ) else { return nil }
        func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: Int(size.width) * scale,
                height: Int(size.height) * scale,
                mipmapped: false
            )
            (d.usage, d.storageMode) = (format == .bgra8Unorm ? [.renderTarget, .shaderRead] : .renderTarget, mode)
            return device.makeTexture(descriptor: d)
        }
        guard let p = texture(.bgra8Unorm, .shared),
              let z = texture(.depth32Float_stencil8, .private) else { return nil }
        (renderer, self.size, self.scale, self.queue, picture, depth) = (r, size, scale, queue, p, z)
        r.fades = false
        r.keepsUp = false
        parts(r)
        for _ in 0 ..< 2000 where !r.isBuilt { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func camera(_ lat: Double, _ lon: Double, _ zoom: Double, _ pitch: Double, _ bearing: Double = 0) -> MapCamera {
        MapCamera(
            middle: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            zoom: zoom,
            pitch: pitch,
            bearing: bearing,
            size: size
        )
    }

    /// A frame that nobody waits for: what it asked for is not there yet.
    func prepare(_ camera: MapCamera) {
        guard let c = queue.makeCommandBuffer() else { return }
        renderer.prepare(camera, c, pixels: SIMD2(picture.width, picture.height))
        c.commit()
    }

    /// One frame. - Returns: seconds of the graphics chip, and the error of the frame
    @discardableResult func draw(_ camera: MapCamera) async -> (gpu: Double, error: (any Error)?) {
        guard let c = queue.makeCommandBuffer() else { return (0, nil) }
        renderer.prepare(camera, c, pixels: SIMD2(picture.width, picture.height))
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = picture
        d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1)
        (d.depthAttachment.texture, d.stencilAttachment.texture) = (depth, depth)
        if let e = c.makeRenderCommandEncoder(descriptor: d) {
            if let flat { flat(e, camera); renderer.take(
                e,
                pixels: SIMD2(picture.width, picture.height),
                ground: flatGround ?? renderer.context.look.ground
            ) }
            renderer.compose(e)
            e.endEncoding()
        }
        await withCheckedContinuation { done in
            c.addCompletedHandler { _ in done.resume() }
            c.commit()
        }
        if flat != nil { renderer.drawn(whole: flatIsWhole) }
        return (c.gpuEndTime - c.gpuStartTime, c.error)
    }

    /// As on a map that stands still: a frame only when the world asks for one.
    /// - Parameter isStill: not before the world asks for no further frame either: what is drawn of a station is chosen ten times a second, and frames may come faster
    /// - Returns: whether it came to `isDone`
    func rest(
        _ camera: MapCamera,
        within seconds: Double = 30,
        isStill: Bool = false,
        until isDone: () throws -> Bool
    ) async rethrows -> Bool {
        var isWanted = true
        renderer.wantsFrame = { isWanted = true }
        // (by the clock: on a busy Mac what is loaded and made beside the frames takes many times longer)
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(seconds) {
            if isWanted {
                isWanted = false
                await draw(camera)
                if !isStill || !isWanted, try isDone() { return true }
            } else {
                // (what is asked for after the last frame asks for no other)
                // (a station that came while this slept is there, but has not been drawn: it has asked for a frame)
                try? await Task.sleep(for: .milliseconds(2))
                if !isStill || !isWanted, try isDone() { return true }
            }
        }
        return false
    }

    /// Red, green, blue, 0…1, at a point of the screen.
    func colour(_ p: CGPoint) -> SIMD3<Double> {
        var v = [UInt8](repeating: 0, count: 4)
        let x = min(picture.width - 1, max(0, Int(p.x) * scale)), y = min(picture.height - 1, max(0, Int(p.y) * scale))
        picture.getBytes(&v, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD3(Double(v[2]), Double(v[1]), Double(v[0])) / 255
    }

    /// The same at many points, out of one piece of the picture: read one by one, thousands take seconds in the simulator.
    func colours(_ points: [CGPoint]) -> [SIMD3<Double>] {
        let at = points.map { (
            x: min(picture.width - 1, max(0, Int($0.x) * scale)),
            y: min(picture.height - 1, max(0, Int($0.y) * scale))
        ) }
        guard let west = at.map(\.x).min(), let east = at.map(\.x).max(), let top = at.map(\.y).min(),
              let foot = at.map(\.y).max() else { return [] }
        let row = (east - west + 1) * 4
        var v = [UInt8](repeating: 0, count: row * (foot - top + 1))
        picture.getBytes(
            &v,
            bytesPerRow: row,
            from: MTLRegionMake2D(west, top, east - west + 1, foot - top + 1),
            mipmapLevel: 0
        )
        return at.map { p in
            let i = (p.y - top) * row + (p.x - west) * 4
            return SIMD3(Double(v[i + 2]), Double(v[i + 1]), Double(v[i])) / 255
        }
    }

    /// All of it: blue, green, red and nothing, a byte each.
    var bytes: [UInt8] {
        let row = picture.width * 4
        var v = [UInt8](repeating: 0, count: row * picture.height)
        picture.getBytes(
            &v,
            bytesPerRow: row,
            from: MTLRegionMake2D(0, 0, picture.width, picture.height),
            mipmapLevel: 0
        )
        return v
    }

    func write(_ path: String) {
        let row = picture.width * 4
        var v = bytes
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let g = CGContext(
                  data: &v,
                  width: picture.width,
                  height: picture.height,
                  bitsPerComponent: 8,
                  bytesPerRow: row,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: info
              ),
              let image = g.makeImage(), let to = CGImageDestinationCreateWithURL(
                  URL(fileURLWithPath: path) as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else { return }
        CGImageDestinationAddImage(to, image, nil)
        CGImageDestinationFinalize(to)
    }
}
