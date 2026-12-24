// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The vehicles as the world draws them: hidden where something is in front, and pale there.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct TrafficTests {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)

    /// Coaches of 25 m from west to east, the first beginning at a place.
    private static func train(_ n: Int, east: Double, north: Double, sea: Double, colour: UInt32 = 0xE3000F, there: Double = 1) -> [Traffic.Coach] {
        (0..<n).map { i in
            let x = Float(east + Double(i) * 25.9)
            var c = Traffic.Coach(rear: SIMD3(x, Float(north), Float(sea)), width: 3, front: SIMD3(x + 25, Float(north), Float(sea)), height: 4, colour: Traffic.colour(colour, there), before: 0.7)
            if i < n - 1 { c.link = 0.9 } else { c.flags |= Traffic.Coach.cabFront }
            if i == 0 { c.flags |= Traffic.Coach.cabRear }
            return c
        }
    }

    @Test func whatIsFurtherAwayComesFirst() {
        let t = Traffic()
        t.begin(round: Self.bern)
        t.add(Self.train(4, east: -50, north: 10, sea: 0))
        t.add(Self.train(3, east: 0, north: 200, sea: 0))
        var order: [Int] = []
        t.order(from: SIMD2(0, -100)) { n, c in #expect(n == order.count); order.append(c) }
        #expect(Set(order) == Set(0..<7) && Set(order.prefix(3)) == [4, 5, 6])
        let away = order.suffix(4).map { abs(Double($0) * 25.9 - 50 + 12.5) }
        #expect(away == away.sorted(by: >))
        // one frame's are gone in the next
        t.begin(round: Self.bern)
        #expect(t.coaches.isEmpty && t.vehicles.isEmpty)
    }

    /// The shader reads what Swift writes.
    @Test func bothSidesAgreeOnAPart() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap { WorldGPU($0) })
        let l = try await gpu.library(TrafficShader.source + "\nkernel void size(device float* out [[buffer(0)]], const device Coach* c [[buffer(1)]]) { out[0] = sizeof(Coach); out[1] = c[1].height; out[2] = c[1].link; out[3] = c[1].doors[2]; }")
        let state = try await gpu.device.makeComputePipelineState(function: try #require(l.makeFunction(name: "size")))
        var two = [Traffic.Coach(), Traffic.Coach(height: 4, link: 0.9, doors: SIMD4(1, 2, 3, 4))]
        let c = try #require(gpu.device.makeCommandQueue()?.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder()), out = try #require(gpu.device.makeBuffer(length: 16))
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&two, length: 2 * MemoryLayout<Traffic.Coach>.stride, index: 1)
        e.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: 4)
        #expect(Int(v[0]) == MemoryLayout<Traffic.Coach>.stride && v[1] == 4 && v[2] == 0.9 && v[3] == 3)
    }

    private static func saturation(_ c: SIMD3<Double>) -> Double { c.max() - c.min() }

    /// A post stands before a train: there the train is seen, but pale, and no stronger where two lie behind each other. Beside it, it has its line's colour, and nothing shines
    /// through between two coaches.
    @MainActor @Test(arguments: [false, true]) func behindAHouseItIsPale(isDark: Bool) async throws {
        let part = TrafficPart(), traffic = Traffic()
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) {
            $0.add(GridPart(Self.bern, height: 540))
            $0.add(part)
        }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 60)
        #expect(p.renderer.troubles == [])
        p.renderer.context.look = isDark ? .dark : .light
        part.blend = { 1 }
        func look(_ trains: [[Traffic.Coach]]) async {
            traffic.begin(round: Self.bern)
            trains.forEach(traffic.add)
            part.drive(traffic)
            for _ in 0..<3 { await p.draw(camera) }
        }
        func colour(_ east: Double, _ north: Double, _ up: Double) throws -> SIMD3<Double> {
            let f = try #require(p.renderer.frame), m = LocalFrame(Self.bern).place(SIMD2(east, north))
            return p.colour(try #require(f.point(f.metres(m, height: 540 + up))))
        }
        await look([])
        let post = try colour(0, 12, 1), ground = try colour(-20, 12, 1)
        await look([Self.train(4, east: -51.8, north: 12, sea: 540)])
        let hidden = try colour(0, 12, 1), open = try colour(-20, 10.4, 1)
        #expect(Self.saturation(open) > 0.5 && simd_distance(open, ground) > 0.2)
        let pale = abs(Self.saturation(hidden) - Self.saturation(post))
        #expect(simd_distance(hidden, post) > 0.03 && pale < 0.45 * Self.saturation(open), "\(post) \(hidden) \(open)")
        // where two coaches meet there is a joint, and no ground
        #expect(Self.saturation(try colour(-26.3, 10.4, 1)) > 0.25)
        await look([Self.train(4, east: -51.8, north: 12, sea: 540), Self.train(4, east: -51.8, north: 12.5, sea: 540), Self.train(4, east: -51.8, north: 13, sea: 540)])
        #expect(simd_distance(try colour(0, 12, 1), hidden) < 0.06)
        // one that is only half there in the open (not heard of) is as strong as the others behind something; with Increase Contrast all are stronger
        await look([Self.train(4, east: -51.8, north: 12, sea: 540, there: 0.5)])
        let (halfHidden, half) = (try colour(0, 12, 1), try colour(-20, 10.4, 1))
        #expect(simd_distance(halfHidden, hidden) < 0.02 && simd_distance(half, open) > 0.1)
        p.renderer.context.look.strong = true
        await look([Self.train(4, east: -51.8, north: 12, sea: 540)])
        let strong = try colour(0, 12, 1)
        #expect(simd_distance(strong, post) > 1.2 * simd_distance(hidden, post))
        p.renderer.context.look.strong = false
        if let folder = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write("\(folder)/traffic-\(isDark).png") }
    }
}
