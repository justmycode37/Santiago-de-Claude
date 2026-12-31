// LOGIC_TEST
import CoreLocation
import Foundation
import ImageIO
import Metal
import QuartzCore
import simd
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Santiago

/// 3D comes with the picture of the flat map laid on the land, before it has any of its own. The app does not build `FlatSight` now, so these say nothing of what is seen in it: for that see
/// `WorldNamesTests.theWorldStepsAsideWhereItHasNoGround`.
@MainActor struct FlatSightTests {
    /// Each place of the ground is where that camera had it, also for one that has moved on meanwhile.
    @Test(arguments: [
        (16.0, 60.0, 80.0),
        (14.2, 45, 200),
        (17.5, 0, 0),
        (9, 30, 340)
    ]) func everyPlaceIsWhereItWas(_ zoom: Double, _ pitch: Double, _ bearing: Double) {
        func camera(_ east: Double, _ zoom: Double, _ turn: Double) -> MapCamera {
            MapCamera(
                middle: .init(latitude: 46.948, longitude: 7.449 + east),
                zoom: zoom,
                pitch: pitch,
                bearing: bearing + turn,
                size: CGSize(width: 402, height: 874)
            )
        }
        let was = camera(0, zoom, 0), at = LocalFrame(was.middle), view = FlatView(was), old = WorldFrame(
            was,
            anchor: at,
            shift: 0,
            rise: 1
        )
        for now in [was, camera(0.001, zoom + 0.4, 20)] {
            let f = WorldFrame(now, anchor: at, shift: 500, raised: 30, rise: 1), m = view.seen(from: f)
            for x in stride(from: 10.0, to: 402, by: 60) { for y in stride(from: 10.0, to: 874, by: 80) {
                guard let hit = old.meet(CGPoint(x: x, y: y), reach: 1e6, land: { _ in 0 }) else { continue }
                let p = at.metres(hit.place), q = m * SIMD3(Float(p.x - f.eye.x), Float(p.y - f.eye.y), 1)
                #expect(abs(Double(q.x / q.z) * 402 - x) < 0.3 && abs(Double(q.y / q.z) * 874 - y) < 0.3)
            } }
        }
    }

    /// A photo from above that is white all over.
    private nonisolated static let white: Data = {
        let out = NSMutableData(), n = 256
        let g = CGContext(
            data: nil,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        g.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: n, height: n))
        let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(to, g.makeImage()!, nil)
        CGImageDestinationFinalize(to)
        return out as Data
    }()

    /// The photos come when a test lets them, not after some time: on a busy Mac that would be all at once.
    private nonisolated final class Gate: Sendable {
        private struct State { var open = 0, waiting: [CheckedContinuation<Void, Never>] = [],
                                   refused: [Int: Int] = [:]
        }
        private let state = Mutex(State())
        /// All come at once, but for the finest ones of the place in the middle: those cannot be had, and one page is lacking for good.
        let lacksOne: Bool
        init(lacksOne: Bool = false) {
            self.lacksOne = lacksOne
        }
        /// How many times the same one was asked for in vain.
        var refused: Int { state.withLock { $0.refused.values.max() ?? 0 } }
        func pass(_ level: Int, _ x: Int, _ y: Int) async throws {
            if lacksOne {
                let at = LocalFrame(FlatSightTests.bern), n = Double(1 << level)
                if level >= 17, x == Int(at.x * n), y == Int(at.y * n) {
                    state.withLock { $0.refused[level, default: 0] += 1 }
                    throw URLError(.notConnectedToInternet)
                }
                return
            }
            await withCheckedContinuation { c in
                let goes = state.withLock { s -> Bool in
                    if s.open > 0 { s.open -= 1; return true }
                    s.waiting.append(c)
                    return false
                }
                if goes { c.resume() }
            }
        }
        /// One more comes; if nobody waits for one, the next that is asked for.
        func letOne() {
            state.withLock { s -> CheckedContinuation<Void, Never>? in
                if s.waiting.isEmpty { s.open = 1; return nil }
                return s.waiting.removeFirst()
            }?.resume()
        }
    }

    /// The land that is in the app, and nothing else ever comes; or the photos too, as they are let.
    private static func feed(photos: Gate? = nil) throws -> TileFeed {
        let land = try LandTests.overview()
        return TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "sight-\(UUID())"),
            fetch: { url in
                let n = url.path.split(separator: "/").suffix(3).compactMap { Int($0.prefix { $0.isNumber }) }
                if url.path.contains("terrain"), n.count == 3,
                   let d = land.tile(TileKey(n[0], n[1], n[2])) { return (d, 200) }
                // (what does not come is answered at once: only so many are loaded at a time, and the rest would never be asked for)
                guard url.path.contains("swissimage"), n.count == 3 else { return (Data(), 404) }
                guard let photos else { throw URLError(.notConnectedToInternet) }
                try await photos.pass(n[0], n[1], n[2])
                return (white, 200)
            }
        )
    }
    /// Seconds that are only used up when something does not come at all: on a busy Mac all takes many times longer.
    private static let long = 300.0
    private nonisolated static let bern = CLLocationCoordinate2D(latitude: 46.948, longitude: 7.449)
    private static let side = 120.0
    /// A flat map of red and blue fields.
    private static func isRed(_ p: SIMD2<Double>)
        -> Bool
    {
        (Int((p.x / side).rounded(.down)) + Int((p.y / side).rounded(.down))) & 1 == 0
    }

    /// - Parameter side: metres of a field
    /// - Returns: the world over that map, with nothing but the coarsest land; nil: this chip cannot take such pictures
    /// - Parameter pictures: MB for the ground's pictures
    /// - Parameter parts: what is in it instead of the land
    private func world(
        photos: Gate? = nil,
        pictures: Int = 24,
        side: Double = side,
        parts: [any WorldPart]? = nil
    ) async throws -> WorldPicture? {
        let feed = try Self.feed(photos: photos),
            p = try #require(await WorldPicture(feed: feed) { r in
                for part in parts ?? [LandPart(pictures: pictures << 20)] { r.add(part) }
            }),
            gpu = p.renderer.gpu
        await p.renderer.context.sight.build()
        guard p.renderer.context.sight.isPossible else {
            // (every phone's can: there a mistake in the program must not pass for a chip without it)
            #expect(!gpu.device.supportsFamily(.apple4), "the program for the picture cannot be built")
            print("NOT TESTED: this chip cannot read in a pass what is drawn there")
            return nil
        }
        (p.renderer.fades, p.renderer.entry.waits, p.renderer.entry.most, p.renderer.context.look.satellite) = (
            true,
            1000,
            1000,
            true
        )
        let source = """
        struct Out { float4 at [[position]]; float2 uv; };
        vertex Out fieldsVertex(uint i [[vertex_id]]) { float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1); return { float4(p, 0, 1), float2(p.x + 1, 1 - p.y) / 2 }; }
        fragment float4 fieldsFragment(Out in [[stage_in]], constant float3x3& to [[buffer(0)]], constant float2& eye [[buffer(1)]]) {
            float3 q = to * float3(in.uv, 1);
            int2 f = int2(floor((q.xy / q.z + eye) / \(side)));
            return ((f.x + f.y) & 1) == 0 ? float4(0.8, 0.1, 0.1, 1) : float4(0.1, 0.1, 0.8, 1);
        }
        """
        let fields = try await gpu.pipeline(
            try await gpu.library(source),
            "fieldsVertex",
            "fieldsFragment",
            into: .map
        ),
              at = LocalFrame(Self.bern)
        p.flat = { e, c in
            let f = WorldFrame(c, anchor: at, shift: 0)
            var to = FlatView(c).seen(from: f).inverse, eye = SIMD2<Float>(Float(f.eye.x), Float(f.eye.y))
            e.setRenderPipelineState(fields)
            e.setFragmentBytes(&to, length: MemoryLayout<simd_float3x3>.stride, index: 0)
            e.setFragmentBytes(&eye, length: 8, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        return p
    }
    /// The share of the places on the screen that have the colour of their field. (Not near its edge: the land is only roughly known.)
    private func right(_ p: WorldPicture) throws -> Double {
        let f = try #require(p.renderer.frame), at = LocalFrame(Self.bern), world = p.renderer.context
        var all = 0, good = 0
        for x in stride(from: 21.0, to: 402, by: 24) { for y in stride(from: 61.0, to: 874, by: 24) {
            guard let hit = f.meet(CGPoint(x: x, y: y), land: { world.height(at: $0) }) else { continue }
            let q = at.metres(hit.place)
            let isRed = Self.isRed(q), round: [SIMD2<Double>] = [
                SIMD2(-15, -15),
                SIMD2(15, -15),
                SIMD2(-15, 15),
                SIMD2(15, 15)
            ]
            guard round.allSatisfy({ Self.isRed(q + $0) == isRed }) else { continue }
            let c = p.colour(CGPoint(x: x, y: y))
            all += 1
            if (c.x > c.z + 0.1) == isRed, abs(c.x - c.z) > 0.1 { good += 1 }
        } }
        return all > 100 ? Double(good) / Double(all) : 0
    }

    /// Nothing of the ground, no fine land, no network: it comes as soon as the flat map is whole, flat, grows, and every place has the colour it had.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theWorldComesWithTheFlatMapsPicture() async throws {
        guard let p = try await world() else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80)
        var covered: [Bool] = []
        (r.covering, p.flatIsWhole) = ({ covered.append($0) }, false)
        #expect(await p.rest(camera, within: Self.long) { r.context.ground?.isThere == true })
        for _ in 0 ..< 20 { await p.draw(camera) }
        #expect(r.blend == 0, "the flat map is not whole itself")
        p.flatIsWhole = true
        await p.draw(camera)
        var rises: [Double] = [], frames = 0
        while rises.last ?? 0 < WorldFrame.rise(pitch: 55), frames < 400 {
            frames += 1
            await p.draw(camera)
            if r.blend > 0 { rises.append(r.frame?.rise ?? 0) }
            if frames == 3 { #expect(r.blend > 0, "in the next frames") }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(rises.first ?? 1 < 0.1 && rises == rises.sorted() && r.blend == 1)
        // (what is compared are the heights as they are known: land that has just come in is still on its way there)
        #expect(try await p.rest(camera, within: Self.long) { try right(p) > 0.97 })
        #expect(covered.isEmpty, "the flat map goes on under it")
        // Short of memory: only the picture in use stays, and the next frame has room for another again.
        let sight = r.context.sight
        #expect(sight.kept == 2)
        r.shrink()
        #expect(sight.kept == 1 && sight.view != nil)
        await p.draw(camera)
        #expect(sight.kept == 2 && sight.isWhole)
        // Half a screen further, and nearer: the picture has gone along.
        let there = p.camera(46.9495, 7.4515, 16.4, 55, 100)
        for _ in 0 ..< 4 { await p.draw(there) }
        #expect(try await p.rest(there, within: Self.long) { try right(p) > 0.97 })
        r.context.feed.rest()
    }

    /// Where there is least of red and of blue on the screen, and how much.
    private func barest(_ p: WorldPicture) -> (share: Double, at: CGPoint) {
        var least = (1.0, CGPoint.zero)
        let ys = [872.0, 873] + Array(stride(from: 61.0, to: 874, by: 16)),
            points = ([0.0, 2, 401] + Array(stride(from: 9.0, to: 402, by: 16)))
            .flatMap { x in ys.map { CGPoint(x: x, y: $0) } }
        for (at, c) in zip(points, p.colours(points)) where max(c.x, c.z) < least.0 { least = (max(c.x, c.z), at) }
        return least
    }

    /// All is there and the flat map is hidden; then the camera is somewhere else at once. The flat map comes back under the world, and goes again.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aLeapIsNotBareForLong() async throws {
        let gate = Gate()
        guard let p = try await world(photos: gate) else { return }
        let r = p.renderer, draws = p.flat
        var shows = true, told: [Bool] = []
        r.covering = { shows = !$0; told.append($0) }
        p.flat = { e, c in if shows { draws?(e, c) } }
        #expect(await p
            .rest(p.camera(46.948, 7.449, 16, 55, 80), within: Self.long) {
                gate.letOne(); return !shows && r.context.ground?.pictures == .all
            })
        #expect(told == [true], "hidden once while the first photos come in: \(told)")
        told = []
        var bare: [Int] = [], frames = 0
        let there = p.camera(46.99, 7.46, 16, 55, 80)
        for _ in 0 ..< 40 {
            await p.draw(there)
            frames += 1
            if barest(p).share < 0.42 { bare.append(frames) }
        }
        let isDone = await p.rest(there, within: Self.long) {
            gate.letOne()
            frames += 1
            if barest(p).share < 0.42 { bare.append(frames) }
            return !shows && told.count > 1 && r.context.ground?.pictures == .all
        }
        #expect(isDone && told == [false, true] && r.blend == 1, "\(told)")
        #expect(bare.allSatisfy { $0 < 12 }, "bare in \(bare.count) of \(frames), the last \(bare.last ?? 0)")
        r.context.feed.rest()
    }

    /// Something of which a place can be missing.
    @MainActor private final class Lacking: WorldPart {
        var isBare = false
        func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
            false
        }
        func encode(
            _ pass: WorldPass,
            _ encoder: any MTLRenderCommandEncoder,
            _ frame: WorldFrame,
            _ world: WorldContext
        ) {}
    }

    /// The flat map is hidden, and then other pages of the ground are wanted than are there: its picture lies on the land still, so it does not come back. Far away it does.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theFlatMapStaysAwayWhileItsPictureIsThere() async throws {
        let ground = GridPart(Self.bern), part = Lacking()
        ground.pictures = .few
        guard let p = try await world(parts: [ground, part]) else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80)
        var told: [Bool] = []
        r.covering = { told.append($0) }
        func draw(_ camera: MapCamera) async {
            await p.draw(camera)
            // (it is told after the frame)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        #expect(await p.rest(camera, within: Self.long) { r.blend == 1 && r.context.sight.counts == 1 })
        #expect(told.isEmpty)
        for _ in 0 ..< 3 {
            (ground.pictures, part.isBare) = (.most, false)
            for _ in 0 ..< 3 { await draw(camera) }
            (ground.pictures, part.isBare) = (.few, true)
            for _ in 0 ..< 3 { await draw(camera) }
        }
        #expect(told == [true] && r.context.sight.counts == 1, "\(told)")
        await draw(p.camera(46.99, 7.46, 16, 55, 80))
        #expect(told == [true, false], "\(told)")
        r.context.feed.rest()
    }

    /// 3D is left: the flat map, hidden until then, needs some frames to have all of itself again. The world stays until it has, flat as it is, and goes in the end though that never comes.
    @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: [true, false]
    ) func theWorldStaysUntilTheFlatMapIsBack(comesBack: Bool) async throws {
        let gate = Gate()
        guard let p = try await world(photos: gate) else { return }
        let r = p.renderer, draws = p.flat
        var shows = true, isThere = true
        r.covering = { shows = !$0; if $0 { isThere = false } }
        r.flatReturns = 1e6
        p.flat = { e, c in if shows, isThere { draws?(e, c) } }
        #expect(await p
            .rest(p.camera(46.948, 7.449, 16, 55, 80), within: Self.long) {
                gate.letOne(); return !shows && r.context.ground?.pictures == .all
            })
        p.flatIsWhole = false
        let flat = p.camera(46.948, 7.449, 16, 0, 80)
        await p.draw(flat)
        for _ in 0 ..< 2000 where !shows { try await Task.sleep(for: .milliseconds(1)) }
        // (a frame begun before it was asked for is none with all of it)
        r.drawn(whole: true)
        for _ in 0 ..< 20 {
            await p.draw(flat)
            #expect(r.blend == 1 && barest(p).share > 0.42, "nothing is under it yet")
        }
        #expect(shows, "it is asked for")
        if comesBack {
            (isThere, p.flatIsWhole) = (true, true)
            var least = 1.0
            let isGone = await p
                .rest(flat, within: Self.long) { least = min(least, barest(p).share); return r.blend == 0 }
            #expect(isGone && least > 0.42, "\(least)")
        } else {
            // (the app was away: the time counts from its return)
            r.isBack(at: CACurrentMediaTime() + 1e6)
            r.flatReturns = 0
            for _ in 0 ..< 5 { await p.draw(flat) }
            #expect(r.blend == 1)
            r.isBack(at: 0)
            #expect(await p.rest(flat, within: Self.long) { r.blend == 0 })
        }
        r.context.feed.rest()
    }

    /// How much of the screen has the flat map's colours and not the white of the photos; and the places without either.
    private func shown(_ p: WorldPicture) -> (flat: Double, bare: Int) {
        var all = 0, flat = 0, bare = 0
        for c in p.colours(stride(from: 9.0, to: 402, by: 16).flatMap { x in
            stride(from: 61.0, to: 874, by: 16).map { CGPoint(x: x, y: $0) }
        }) {
            all += 1
            if abs(c.x - c.z) > 0.2 { flat += 1 }
            if max(c.x, c.z) < 0.42 { bare += 1 }
        }
        return (Double(flat) / Double(all), bare)
    }

    /// The land's heights come after the first frames, in which far too many pages are wanted: the ground is as sharp in the end as there is room for. (There is
    /// for all of it: 32 pages of 33, one of them cannot be had.)
    @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"),
        arguments: 1 ... 4
    ) func theGroundIsNotCoarserThanItNeedBe(_ run: Int) async throws {
        guard let p = try await world(photos: Gate(lacksOne: true), pictures: 48) else { return }
        let land = try #require(p.renderer.context.ground as? LandPart), camera = p.camera(46.948, 7.449, 15.5, 55, 80)
        // (first it comes to rest, whatever it looks like then: a wrong one would else only be known after all the time there is. The lost page is asked for again now and then.)
        let feed = p.renderer.context.feed, ring = p.renderer.context.gpu.ring
        var last = -1, looks = 0, since = ContinuousClock.now
        let rests = await p.rest(camera, within: Self.long) {
            looks += 1
            if ring.frame != last || land.isAtWork || feed.isBusy { (last, looks, since) = (ring.frame, 0, .now) }
            return looks > 50 && since.duration(to: .now) > .milliseconds(300)
        }
        let q = land.picture.pages
        #expect(
            rests && q.lacking <= 1 && q.bare == 0 && q.strain == 1,
            "at rest \(rests), \(land.picture.numbers), \(land.picture.pages.bare) bare, moving \(land.picture.pages.moving), at work \(land.isAtWork), feed \(p.renderer.context.feed.isBusy) \(p.renderer.context.feed.counts), \(land.picture.pages.wishes)"
        )
        p.renderer.context.feed.rest()
    }

    /// Who goes nearer right after 3D has come sees the ground's own pages, however coarse, and not the picture of where they were before, drawn out over the land.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func thePictureOfBeforeIsNotDrawnOut() async throws {
        let gate = Gate(lacksOne: true)
        // (room for all pages: with less, all is coarser or not, as the photos come in, and with it which page is lacking)
        guard let p = try await world(photos: gate, pictures: 64) else { return }
        let r = p.renderer, draws = p.flat, first = p.camera(46.948, 7.449, 15.5, 55, 80)
        var shows = true
        r.covering = { shows = !$0 }
        p.flat = { e, c in if shows { draws?(e, c) } }
        let land = try #require(r.context.ground as? LandPart)
        // (all the others are there; or it was asked for four times, and nothing took its place)
        _ = await p
            .rest(first, within: Self.long) {
                !shows && r.blend == 1 && land.picture.numbers.missing == 1 && land.picture.numbers.strain == 1 || gate
                    .refused > 3
            }
        #expect(!shows && r.blend == 1 && land.picture.numbers.missing == 1)
        #expect(r.context.sight.view != nil && land.pictures == .most, "\(land.pictures)")
        #expect(r.context.sight.kept == 1, "the flat map is hidden, no more are taken")
        // (in steps, as under two fingers)
        for i in 1 ... 4 {
            await p.draw(p.camera(46.948, 7.449, 15.5 + Double(i) * 0.1, 55, 80))
            // (how many of the finer pages have come by then is a matter of the Mac's speed: what counts is that there is one everywhere, and not all of them)
            #expect(
                !shows && !land.isBare && land.pictures != .all && r.context.sight.view != nil,
                "step \(i): \(land.pictures), bare \(land.isBare)"
            )
        }
        #expect(shown(p) == (0, 0))
        // A zoom level away nothing is left of it.
        await p.draw(p.camera(46.948, 7.449, 16.6, 55, 80))
        #expect(shows || r.context.sight.view == nil)
        r.context.feed.rest()
    }

    /// A frame of the flat map with tiles missing in it does not come into the place of a whole one.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func aTornFlatMapIsNotLaidOnTheLand() async throws {
        guard let p = try await world() else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80)
        #expect(await p
            .rest(camera, within: Self.long) { r.blend == 1 && (r.frame?.rise ?? 0) >= WorldFrame.rise(pitch: 55) })
        // (nothing is drawn: all of it is missing)
        (p.flat, p.flatIsWhole) = ({ _, _ in }, false)
        for _ in 0 ..< 6 { await p.draw(camera) }
        // (the land is as coarse as it was at first: a few places are a little beside theirs)
        #expect(try right(p) > 0.9)
        r.context.feed.rest()
    }

    /// What comes into view beside the picture has its colours, one after the other as in it, and softer the further out: no point of its edge is drawn out into a line, and
    /// no field stands there that would be another place's.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func besideThePictureNothingIsDrawnOut() async throws {
        guard let p = try await world(side: 7) else { return }
        let r = p.renderer
        #expect(await p
            .rest(p.camera(46.948, 7.449, 16, 45), within: Self.long) {
                r.blend == 1 && (r.frame?.rise ?? 0) >= WorldFrame.rise(pitch: 45)
            })
        // (the map goes on without a whole picture, so the last one stays: a little further to the east its edge lies on the screen)
        p.flatIsWhole = false
        let there = p.camera(46.948, 7.4494, 16, 45)
        for _ in 0 ..< 4 { await p.draw(there) }
        #expect(r.context.sight.counts > 0)
        let from = 402 - 0.0004 / 360 * 512 * pow(2, 16.0)
        /// How much the colour changes from one point to the next, so far beside the edge.
        func change(_ past: ClosedRange<Double>) -> Double {
            var all: [Double] = []
            for y in stride(from: 380.0, through: 500, by: 3) { for x in stride(
                from: from + past.lowerBound,
                to: from + past.upperBound,
                by: 1
            ) {
                let a = p.colour(CGPoint(x: x, y: y)), b = p.colour(CGPoint(x: x + 1, y: y))
                all.append(abs(a.x - a.z - b.x + b.z))
            } }
            return all.reduce(0, +) / Double(max(1, all.count))
        }
        let inside = change(-40 ... -5), near = change(3 ... 12), far = change(26 ... 35)
        #expect(inside > 0.05, "\(inside)")
        #expect(near > inside * 0.25, "\(near) of \(inside)")
        #expect(far < near / 2, "\(far) of \(near)")
        r.context.feed.rest()
    }

    /// On tilted land a pixel is some times as long as it is wide in the picture: its softness begins beside the edge and grows without a leap, or there would be a seam along it.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theSoftnessBesideThePictureGrowsWithoutASeam() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)), side = 256, count = 4 * 200
        // (each level of the picture has its number for a colour: what is read is how soft it is)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: side,
            height: side,
            mipmapped: true
        )
        (d.usage, d.storageMode, d.pixelFormat) = (.shaderRead, .shared, .rgba16Float)
        let picture = try #require(gpu.device.makeTexture(descriptor: d))
        for level in 0 ..< picture.mipmapLevelCount {
            let n = side >> level
            picture.replace(
                region: MTLRegionMake2D(0, 0, n, n),
                mipmapLevel: level,
                withBytes: [SIMD4<Float16>](repeating: SIMD4(repeating: Float16(level)), count: n * n),
                bytesPerRow: n * 8
            )
        }
        let library = try await gpu.library(GroundShader.source + """

        kernel void softness(texture2d<float> sight [[texture(0)]], device float* out [[buffer(0)]], constant float4& d [[buffer(1)]], uint i [[thread_position_in_grid]]) {
            float2 size = float2(sight.get_width(), sight.get_height());
            out[i] = groundFlat(sight, float2(1, 0.4) + float2(float(i) / 4 / size.x, 0), d.xy / size, d.zw / size).r;
        }
        """)
        let state = try await gpu.device
            .makeComputePipelineState(function: #require(library.makeFunction(name: "softness"))),
            queue = try #require(gpu.device.makeCommandQueue())
        // (how many texels from one pixel to the next, across and down; and how soft that is by itself)
        let all: [(steps: SIMD4<Float>, soft: Double)] = [
            (SIMD4(8, 0, 0, 2), 1),
            (SIMD4(0, 2, 8, 0), 1),
            (SIMD4(5, 5, -1.5, 1.5), 1.1),
            (SIMD4(4, 0, 0, 4), 2),
            (SIMD4(0, 0, 0, 2), 0),
            (SIMD4(repeating: 0), 0)
        ]
        for (steps, atTheEdge) in all {
            let out = try #require(gpu.device.makeBuffer(length: count * 4, options: .storageModeShared)),
                c = try #require(queue.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder())
            var given = steps
            e.setComputePipelineState(state)
            e.setTexture(picture, index: 0)
            e.setBuffer(out, offset: 0, index: 0)
            e.setBytes(&given, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
            e.dispatchThreads(
                MTLSize(width: count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1)
            )
            e.endEncoding()
            await withCheckedContinuation { done in
                c.addCompletedHandler { _ in done.resume() }
                c.commit()
            }
            #expect(c.error == nil)
            let soft = UnsafeBufferPointer(start: out.contents().assumingMemoryBound(to: Float.self), count: count)
                .map { Double($0) }
            let leap = zip(soft, soft.dropFirst()).map { abs($1 - $0) }.max() ?? 9
            #expect(abs(soft[0] - atTheEdge) < 0.3, "\(steps): \(soft[0])")
            #expect(soft.allSatisfy(\.isFinite) && leap < 0.4, "\(steps): \(leap) levels at once")
            // (200 texels beside it: 70 of them in one)
            #expect(abs(soft[count - 1] - log2(70)) < 0.6, "\(steps): \(soft[count - 1])")
        }
    }

    /// Another look: the old one's picture is not laid on the new one's land, nor is what the map still shows of the old one.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func anotherLookHasAnotherPicture() async throws {
        guard let p = try await world() else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80)
        #expect(await p.rest(camera, within: Self.long) { r.blend == 1 })
        #expect(r.context.sight.view != nil)
        (p.flatGround, r.context.look) = (r.context.look.ground, .dark)
        for _ in 0 ..< 4 {
            await p.draw(camera)
            #expect(r.context.sight.view == nil)
        }
        p.flatGround = nil
        await p.draw(camera)
        #expect(r.context.sight.view != nil, "the new style is there")
        r.context.feed.rest()
    }

    /// To the flat map and back: 3D waits for a new picture, and does not take the one of the time before.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func whoComesBackSeesNoOldPicture() async throws {
        guard let p = try await world() else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80)
        #expect(await p.rest(camera, within: Self.long) { r.blend == 1 })
        #expect(await p.rest(p.camera(46.948, 7.449, 16, 0, 80), within: Self.long) { r.blend == 0 })
        #expect(r.context.sight.view == nil)
        p.flatIsWhole = false
        for _ in 0 ..< 20 { await p.draw(camera) }
        #expect(r.blend == 0, "the flat map is not whole yet")
        p.flatIsWhole = true
        #expect(await p.rest(camera, within: Self.long) { r.blend == 1 })
        r.context.feed.rest()
    }

    /// The photos come one by one, over the flat map's picture: in no frame is there a place without either, not even faintly. (Red, blue and white, and all
    /// between, have more of red or of blue in them than the ground without a picture has.)
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func nothingIsBareWhileThePhotosCome() async throws {
        let gate = Gate()
        guard let p = try await world(photos: gate) else { return }
        let r = p.renderer, camera = p.camera(46.948, 7.449, 16, 55, 80), bare = GroundPicture.plain(r.context.look)
        var least: [(share: Double, at: CGPoint)] = [], few = 0
        let isDone = await p.rest(camera, within: Self.long) {
            guard r.blend > 0, let g = r.context.ground else { return false }
            least.append(barest(p))
            if g.pictures == .few { few += 1 }
            gate.letOne()
            return g.pictures == .all && r.blend == 1 && (r.frame?.rise ?? 0) >= WorldFrame.rise(pitch: 55)
        }
        #expect(isDone && few > 5, "it was there before its photos")
        let worst = try #require(least.enumerated().min { $0.element.share < $1.element.share })
        #expect(Double(max(bare.x, bare.z)) < 0.36)
        #expect(worst.element.share > 0.42, "in frame \(worst.offset) of \(least.count), at \(worst.element.at)")
        r.context.feed.rest()
    }
}
