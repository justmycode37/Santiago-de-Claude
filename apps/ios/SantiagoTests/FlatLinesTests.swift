import CoreLocation
import Metal
import simd
import Testing
@testable import Santiago

/// The map's lines on the flat map, drawn into a picture of their own over a street.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct FlatLinesTests {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)

    /// In a tunnel a line has no edge: what lies over it, streets and houses, is seen there as it is, and not a band in the colour of the map's paper.
    @Test func inATunnelTheEdgeCoversNothing() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), lines = FlatLines(device: device), side = 200
        func at(_ east: Double) -> CLLocationCoordinate2D {
            LiveGeo.offset(Self.bern, east: east, north: 0)
        }
        // (80 m to each side of the middle; the eastern half is a tunnel)
        lines
            .lines = [LinePart.Line(way: WorldLine(ways: [[at(-300), at(300)]], tunnels: [0.5 ... 1])) { _ in
                LinePart.Look(
                    colour: SIMD4(1, 1, 1, 1),
                    width: 20,
                    dash: nil,
                    isRound: false,
                    paper: SIMD3(0.96, 0.96, 0.96),
                    isEdge: true
                )
            }]
        let size = CGSize(width: side, height: side), camera = MapCamera(
            middle: Self.bern,
            zoom: MapZoom.zoom(metresPerPoint: 0.8, latitude: Self.bern.latitude),
            pitch: 0,
            bearing: 0,
            size: size
        )
        func texture(_ format: MTLPixelFormat) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: side,
                height: side,
                mipmapped: false
            )
            // (a depth texture is the GPU's alone: the simulator ends the app otherwise)
            (d.usage, d.storageMode) = (.renderTarget, format == WorldGPU.colour ? .shared : .private)
            return try #require(device.makeTexture(descriptor: d))
        }
        let picture = try texture(WorldGPU.colour), depth = try texture(.depth32Float_stencil8),
            queue = try #require(device.makeCommandQueue())
        func colour(_ x: Int) -> [Int] {
            var c = [UInt8](repeating: 0, count: 4)
            picture.getBytes(&c, bytesPerRow: 4, from: MTLRegionMake2D(x, side / 2, 1, 1), mipmapLevel: 0)
            return c.map(Int.init)
        }
        for _ in 0 ..< 500 {
            let pass = MTLRenderPassDescriptor(), commands = try #require(queue.makeCommandBuffer())
            pass.colorAttachments[0].texture = picture
            // (the street)
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0.5, blue: 0, alpha: 1)
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth
            pass.stencilAttachment.texture = depth
            let e = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
            lines.draw(e, camera, pixels: SIMD2(Float(side), Float(side)))
            e.endEncoding()
            commands.commit()
            await commands.completed()
            if colour(40).min()! > 200 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let free = colour(40), under = colour(170), street = colour(170).indices.map { [0, 128, 0, 255][$0] }
        #expect(free.min()! > 200, "in the open it is there: \(free)")
        #expect(zip(under, street).allSatisfy { abs($0 - $1) < 6 }, "in the tunnel the street is as it was: \(under)")
    }
}
