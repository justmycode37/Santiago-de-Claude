// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// 60 m over the land of these tests.
@MainActor private final class BridgeEverywhere: WorldDecks {
    func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
              on way: WorldWay) -> (height: Double, before: Float)?
    {
        (
            600,
            1
        )
    }
}

/// The map's lines in the world: which corners they get, how they go through a mountain, and that they are seen through what hides them.
struct WorldLineTests {
    init() throws {
        try RulesDoor.open()
    }

    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
    /// A place so many metres east and north of there.
    private static func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        LocalFrame(bern).place(SIMD2(
            east,
            north
        ))
    }
    private static func corners(_ l: WorldLine, up: Double = 500) -> WorldLines {
        WorldLines([l], eye: bern, up: up)
    }

    // MARK: Corners

    @Test func nearCornersAreCloseAndFarOnesFew() throws {
        let c = Self.corners(WorldLine(ways: [[Self.at(-200, 0), Self.at(200_000, 0)]])).corners
        #expect(c.count > 100 && c.count < 900, "\(c.count)")
        #expect(c.first?.starts == true && c.dropFirst().allSatisfy { !$0.starts })
        #expect(zip(c, c.dropFirst()).allSatisfy { $0.along < $1.along })
        #expect(try abs(#require(c.last).along - 200_200) < 1)
        for (a, b) in zip(c, c.dropFirst()) { #expect(b.along - a.along <= max(
            WorldLines.nearest,
            0.021 * hypot(b.along - 200, 500)
        )) }
    }

    /// As the eye comes nearer corners are added; those that were there stay where they are.
    @Test func cornersStayWhereTheyAre() {
        let l = WorldLine(ways: [[Self.at(0, 100), Self.at(5000, 100)]])
        let far = Set(Self.corners(l, up: 3000).corners.map { Int(($0.along * 10).rounded()) }),
            near = Set(Self.corners(
                l,
                up: 400
            ).corners.map { Int(($0.along * 10).rounded()) })
        #expect(far.isSubset(of: near) && near.count > far.count * 2)
    }

    @Test func aBendIsKept() {
        let l = WorldLine(ways: [[Self.at(0, 0), Self.at(3003, 0), Self.at(3003, 2000)]])
        #expect(Self.corners(l, up: 5000).corners.contains { abs($0.along - 3003) < 0.5 })
    }

    @Test func onlyTheAskedPartIsThere() {
        let l = WorldLine(ways: [[Self.at(0, 0), Self.at(1000, 0)]], trim: 0.25 ... 0.5), c = Self.corners(l).corners
        #expect(abs(c[0].along - 250) < 0.1 && abs(c.last!.along - 500) < 0.1 && c[0].starts)
        #expect(Self.corners(WorldLine(ways: [[Self.at(0, 0)], []])).corners.isEmpty)
        #expect(Self.corners(WorldLine(ways: [[Self.at(5, 5), Self.at(5, 5)]])).corners.isEmpty)
    }

    @Test func hundredsOfTracksStayWithinTheLimit() {
        let ways = (0 ..< 3000).map { k in [
            Self.at(Double(k), 0),
            Self.at(Double(k), 400),
            Self.at(Double(k) + 300, 800)
        ] }
        let c = Self.corners(WorldLine(ways: ways)).corners
        #expect(c.count <= WorldLines.most && c.count(where: \.starts) == 3000)
    }

    /// The direction tells a bridge from the one it crosses.
    @Test func aCornerKnowsWhereTheLineGoes() throws {
        let l = Self.corners(WorldLine(ways: [
            [Self.at(0, 0), Self.at(0, 500), Self.at(500, 500)],
            [Self.at(900, 0), Self.at(800, 0)]
        ]))
        let last = l.corners.lastIndex { $0.starts }, second = try #require(last)
        #expect(l.toward(0).y > 1 && abs(l.toward(0).x) < 0.1, "north")
        #expect(l.toward(second - 1).x > 1 && abs(l.toward(second - 1).y) < 0.1, "east, up to its last corner")
        #expect(l.toward(second).x < -1 && l.toward(l.corners.count - 1).x < -1, "west")
    }

    // MARK: Tunnels

    /// Under a mountain of 900 m from 500 to 560 m: a little deeper than straight (`deep`, as the shared rules have it), and never above the land.
    private static let deep = 12.0
    @Test func aTunnelIsStraight() throws {
        let l = Self.corners(WorldLine(ways: [[Self.at(0, 0), Self.at(4000, 0)]], tunnels: [0.25 ... 0.75]))
        func land(_ s: Double) -> Double {
            s <= 1000 ? 500 : s >= 3000 ? 560 : 500 + 900 * sin(
                (s - 1000) / 2000 * .pi
            ) +
                (s - 1000) * 0.03
        }
        /// The same by the place: the line goes east from the middle.
        func at(_ c: CLLocationCoordinate2D) -> Double {
            land(LocalFrame(Self.bern).metres(c).x)
        }
        let z = l.heights(l.corners.map { land($0.along) }) { c, _, _ in at(c) }
        for (c, h) in zip(l.corners, z) {
            let h = try #require(h)
            if c.tunnel == nil { #expect(h == land(c.along)) }
            else {
                #expect(abs(h - (500 + (c.along - 1000) * 0.03)) <= Self.deep + 0.1 && h <= land(c.along))
            }
        }
        #expect(l.corners.contains { abs($0.along - 1000) < 0.1 } && l.corners.contains { abs($0.along - 3000) < 0.1 })
        // one portal beyond the land that is known: level from the other
        let half = l
            .heights(l.corners.map { $0.along > 2000 ? nil : land($0.along) }) { c, _, _ in
                LocalFrame(Self.bern).metres(c).x > 2000 ? nil : at(c)
            }
        #expect(zip(l.corners, half).allSatisfy { $0.along > 3000 ? $1 == nil : $1 != nil })
        let none = l.heights(l.corners.map { land($0.along) }) { _, _, _ in nil }
        #expect(
            zip(l.corners, none).allSatisfy { ($0.tunnel == nil) == ($1 != nil) },
            "a gap, not a line over the hill"
        )
    }

    /// A train is in the tunnel: the line behind it and the line ahead meet at it, deep under the mountain, as high as without it.
    @Test(arguments: [0.3, 0.5, 0.74]) func aTrainInATunnelDoesNotLiftItsLine(share: Double) throws {
        let way = [Self.at(0, 0), Self.at(4000, 0)]
        func land(_ c: CLLocationCoordinate2D) -> Double {
            let s = LocalFrame(Self.bern).metres(c)
                .x; return s <= 1001 ? 500 : s >= 2999 ? 560 : 2500
        }
        for trim in [0 ... share, share ... 1] {
            let l = Self.corners(WorldLine(ways: [way], trim: trim, tunnels: [0.25 ... 0.75])),
                z = l.heights(l.corners.map { land(WorldLines.place($0.at)) }) { c, _, _ in land(c) }
            #expect(l.corners.contains { abs($0.along - share * 4000) < 0.1 && $0.tunnel != nil })
            for (c, h) in zip(l.corners, z) where c.tunnel != nil { #expect(
                abs(try #require(h) - (500 + (c.along - 1000) * 0.03)) <= Self.deep + 0.2,
                "\(c.along)"
            ) }
        }
    }

    /// A bridge right up to a tunnel in a cliff of 60 m, a second tunnel 6 m behind the first: no step up to the top of the rock.
    @Test func aTunnelBeginsAtTheEndOfItsBridge() throws {
        let l = Self.corners(WorldLine(ways: [[Self.at(0, 0), Self.at(2000, 0)]], tunnels: [0.5 ... 0.6, 0.603 ... 1])),
            frame = LocalFrame(Self.bern)
        func height(_ s: Double) -> Double {
            s < 999.9 ? 500 : s > 1200.1 && s < 1205.9 ? 520 : 560
        }
        var asked: [Double] = []
        let z = l.heights(l.corners.map { height($0.along) }) { c, toward, line in
            asked.append(frame.metres(c).x)
            #expect(line == 0 && abs(toward.y) <= 0.01 * abs(toward.x))
            return height(frame.metres(c).x)
        }
        #expect(zip(asked, [990.0, 1203, 1203, 2000]).allSatisfy { abs($0 - $1) < 0.1 } && asked.count == 4, "\(asked)")
        let near = zip(l.corners, z).filter { abs($0.0.along - 1000) < 30 }
        #expect(near.count > 4)
        for (c, h) in near { #expect(try abs(#require(h) - 500) < 4, "\(c.along)") }
        let second = zip(l.corners, z).first { $0.0.along > 1205 }
        #expect(try abs(#require(second?.1) - 520) < 1)
    }

    /// The tunnel is known from 15 m before its mouth, where the line is still on its bridge, 30 m over the slope: it does not fall off it. Under a
    /// valley far inside it stays below the land.
    @Test func aTunnelThatBeginsOnTheBridgeHasNoStep() throws {
        let l = Self.corners(WorldLine(ways: [[Self.at(0, 0), Self.at(2000, 0)]], tunnels: [0.25 ... 0.75]))
        func land(_ s: Double) -> Double {
            s < 515 ? 470 : abs(s - 1000) < 100 ? 480 : 560
        }
        let z = try l.heights(l.corners.map { land($0.along) }) { _, _, _ in 500 }.map { try #require($0) }
        let inside = zip(l.corners, z).filter { $0.0.tunnel != nil }
        #expect(inside.contains { $0.0.along < 515 } && inside.contains { abs($0.0.along - 1000) < 50 })
        #expect(abs(try #require(inside.first).1 - 500) < 0.01)
        for (c, h) in inside where c.along < 800 { #expect(
            h <= 500 && h >= 500 - (c.along - 500) * 0.15 - 0.01,
            "\(c.along)"
        ) }
        for (c, h) in inside where abs(c.along - 1000) < 100 { #expect(h <= 480) }
    }

    // MARK: Drawn

    private static func line(
        _ way: WorldLine,
        _ colour: SIMD4<Float> = SIMD4(0, 0, 1, 1),
        width: Double = 8,
        dash: [Double]? = nil
    ) -> LinePart.Line {
        LinePart.Line(way: way) { _ in LinePart.Look(colour: colour, width: width, dash: dash, isRound: true) }
    }

    /// `look`: gets the picture and where on the screen a place is.
    private func draw(
        _ lines: [LinePart.Line],
        pitch: Double = 60,
        zoom: Double = 16,
        decks: (any WorldDecks)? = nil,
        _ look: (WorldPicture, (Double, Double, Double) throws -> CGPoint) throws -> Void
    ) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let part = LinePart()
        part.lines = lines
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(GridPart(Self.bern, height: 540))
                $0.add(part)
            }
        let p = try #require(made), c = p.camera(Self.bern.latitude, Self.bern.longitude, zoom, pitch)
        #expect(p.renderer.troubles == [])
        p.renderer.context.decks = decks
        for _ in 0 ..< 200 where !part.isSettled { await p.draw(c); try await Task.sleep(for: .milliseconds(5)) }
        let out = await p.draw(c), f = try #require(p.renderer.frame)
        #expect(out.error == nil && part.isSettled)
        if let folder = ProcessInfo.processInfo
            .environment["WORLD_PICTURES"]
        {
            p.write("\(folder)/lines-\(lines.count)-\(Int(pitch))-\(lines[0].way.tunnels.count).png")
        }
        try look(p) { e, n, up in try #require(f.point(f.metres(Self.at(e, n), height: 540 + up))) }
    }

    /// Across, 40 m behind the post of 100 m: in full colour beside it, faintly through it.
    @Test func aLineIsSeenThroughAHouse() async throws {
        try await draw([Self.line(WorldLine(ways: [[Self.at(-300, 40), Self.at(300, 40)]]))]) { p, at in
            let free = p.colour(try at(-30, 40, 0)), behind = p.colour(try at(0, 40, 0)), post = p.colour(try at(
                0,
                0,
                60
            ))
            #expect(free.z > 0.9 && free.x < 0.1, "\(free)")
            #expect(behind.x > 0.35 && behind.z > post.z + 0.15 && behind.z < 0.7, "\(behind)")
            #expect(p.colour(try at(-30, 60, 0)).z < 0.95)
        }
    }

    /// The buffers are full: the line there is stays, in its own colour, and the new one comes once there is room again.
    @Test func aLineWithoutRoomWaits() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let part = LinePart()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                Self.bern,
                height: 540
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 16, 60),
            arena = p.renderer.gpu.arena
        func colour(_ north: Double) throws -> SIMD3<Double> {
            let f = try #require(p.renderer.frame), c = p.colour(try #require(f.point(f.metres(
                Self.at(-30, north),
                height: 540
            ))))
            return SIMD3(Double(c.x), Double(c.y), Double(c.z))
        }
        func isBlue(_ north: Double) throws -> Bool {
            let c = try colour(north); return c.z > 0.9 && c.x < 0.1
        }
        func isRed(_ north: Double) throws -> Bool {
            let c = try colour(north); return c.x > 0.9 && c.z < 0.1
        }
        func draw(_ isDone: () throws -> Bool) async throws {
            for _ in 0 ..<
                200 { await p.draw(camera); if try isDone() { return }; try await Task.sleep(for: .milliseconds(5)) }
        }
        part.lines = [Self.line(WorldLine(ways: [[Self.at(-300, 40), Self.at(300, 40)]]))]
        try await draw { part.isSettled }
        #expect(try isBlue(40))
        let limit = arena.limit
        var others: [WorldArena.Slice] = []
        arena.limit = 0
        for n in [1 << 20, 1 << 14, 256] { while let s = arena.take(n) { others.append(s) } }
        part.lines = [Self.line(WorldLine(ways: [[Self.at(-300, -40), Self.at(300, -40)]]), SIMD4(1, 0, 0, 1))]
        for _ in 0 ..< 30 { await p.draw(camera); try await Task.sleep(for: .milliseconds(5)) }
        #expect(try isBlue(40) && !isRed(-40) && !part.isSettled)
        arena.limit = limit
        others.forEach { arena.give($0, after: 0) }
        // (nobody could give any back, so it is asked for again only after some seconds: `WorldArena.pause`, twice as long after one more refusal)
        let isThere = try await p
            .rest(camera, within: min(WorldArena.latest, arena.pause * 2) + 6) {
                try part.isSettled && !isBlue(40) && isRed(-40)
            }
        #expect(isThere)
    }

    /// Other lines while the last ones are chosen, and a bridge a moment after them: a map that stands still shows both.
    @Test func whatComesMeanwhileIsDrawnAtRest() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let part = LinePart(), bridge = BridgeEverywhere()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                Self.bern,
                height: 540
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 16, 60)
        func isBlue(_ north: Double, up: Double = 0) throws -> Bool {
            let f = try #require(p.renderer.frame)
            let spot = f.point(f.metres(Self.at(-60, north), height: 540 + up))
            let c = p.colour(try #require(spot))
            return c.z > 0.9 && c.x < 0.1
        }
        part.lines = [Self.line(WorldLine(ways: [[Self.at(-300, -40), Self.at(300, -40)]]))]
        await p.draw(camera)
        #expect(!part.isSettled)
        part.lines = [Self.line(WorldLine(ways: [[Self.at(-300, 40), Self.at(300, 40)]]))]
        let other = try await p.rest(camera) { try part.isSettled && isBlue(40) }
        #expect(try other && !isBlue(-40))
        var told = 0
        p.renderer.heightsMoved = { told += 1 }
        p.renderer.context.decks = bridge
        let onBridge = try await p.rest(camera) { try part.isSettled && isBlue(40, up: 60) }
        #expect(onBridge)
        #expect(told > 0, "what stands there hears of the bridge, on a map at rest too")
        // Memory runs short: what is in the picture stays. Not in it, it goes, and is there again when the world is.
        part.shrink()
        #expect(part.isSettled)
        p.renderer.context.isSeen = false
        part.shrink()
        #expect(!part.isSettled)
        let again = try await p.rest(camera) { try part.isSettled && isBlue(40, up: 60) }
        #expect(again)
    }

    /// Under level ground, 4 m deep at most: fainter from portal to portal, however near under it lies, its middle and its edges alike, and with no hard rim. But one that is faint already is no stronger than before the tunnel.
    @Test(arguments: [(alpha: Float(1), under: 0.3), (0.25, 0.25)]) func aTunnelIsFainter(line: (
        alpha: Float,
        under: Double
    )) async throws {
        var seen: [(free: Double, under: [Double])] = []
        for colour in [SIMD4<Float>(1, 0, 0, line.alpha), SIMD4(0, 0, 1, line.alpha)] {
            try await draw([Self.line(
                WorldLine(ways: [[Self.at(-300, -40), Self.at(300, -40)]], tunnels: [0.45 ... 0.9]),
                colour
            )]) { p, at in
                seen.append((
                    p.colour(try at(-60, -40, 0)).z,
                    try (-12 ... 12).map { let c = try at(60, -40, -4); return p.colour(CGPoint(
                        x: c.x,
                        y: c.y + Double($0)
                    )).z }
                ))
            }
        }
        guard seen.count == 2 else { return }
        // (the blue line's blue less the red one's is what the line covers, whatever the ground's colour)
        let free = seen[1].free - seen[0].free, under = zip(seen[1].under, seen[0].under).map { $0 - $1 }
        #expect(
            abs(free - Double(line.alpha)) < 0.05 && abs(under.max()! - line.under) < 0.07,
            "\(free), \(under)"
        )
        // (from the middle outward it only gets less, and by a little from one point to the next)
        let out = [Array(under[12...]), Array(under[...12].reversed())]
        #expect(
            out.allSatisfy { zip($0, $0.dropFirst()).allSatisfy { $1 < $0 + 0.02 && $0 - $1 < 0.5 * line.under } },
            "\(under)"
        )
    }

    /// Behind the traveller it is pale as on paper: what lies under it, a rail, is not seen through it as a second line. Ahead it has its full colour, and between them no step.
    @Test func behindTheTravellerNothingShinesThrough() async throws {
        let way = WorldLine(ways: [[Self.at(-300, -40), Self.at(300, -40)]]), rail = Self.line(
            way,
            SIMD4(0, 1, 0, 1),
            width: 2
        )
        for paper in [SIMD3<Float>(0.9, 0.9, 0.9), nil] {
            let own = LinePart.Line(way: way) { _ in LinePart.Look(
                colour: SIMD4(0, 0, 1, 1),
                width: 10,
                dash: nil,
                isRound: true,
                passed: LinePassed(share: 0.5),
                pale: 0.4,
                paper: paper
            ) }
            try await draw([rail, own]) { p, at in
                let c = p.colour(try at(-90, -40, 0)), ahead = p.colour(try at(20, -40, 0))
                #expect(ahead.z > 0.95 && ahead.x < 0.05 && ahead.y < 0.05, "\(ahead)")
                if paper != nil { #expect(
                    abs(c.x - 0.54) < 0.04 && abs(c.y - 0.54) < 0.04 && abs(c.z - 0.94) < 0.04,
                    "\(c)"
                ) } else { #expect(c.y - c.x > 0.3, "\(c)") }
                let run = try stride(from: -90.0, through: 0, by: 1)
                    .map { p.colour(try at($0, -40, 0)).z - p.colour(try at(
                        $0,
                        -40,
                        0
                    )).x }
                #expect(zip(run, run.dropFirst()).allSatisfy { abs($0 - $1) < 0.08 }, "\(run)")
            }
        }
    }

    /// The post stands on the line that runs along the ground towards the eye: in front of it nothing covers the line.
    @Test func aLineInFrontCoversTheGround() async throws {
        try await draw([Self.line(
            WorldLine(ways: [[Self.at(3, -200), Self.at(3, -5)]]),
            SIMD4(0, 0, 1, 0.5)
        )]) { p, at in
            let on = p.colour(try at(3, -40, 0)), beside = p.colour(try at(12, -40, 0))
            #expect(on.z > beside.z * 0.5 + 0.4 && on.x < beside.x)
        }
    }

    /// It is as wide as it is to be up to both edges, though the ground is nearer to the eye at the lower one; and one that lies 18 m under the ground is not seen, not at its upper edge either.
    @Test(arguments: [
        WorldFrame.flat + 0.01,
        2.4,
        2.74,
        3,
        5,
        8,
        12
    ]) func aLineHasBothItsEdgesAsTheMapGetsFlat(pitch: Double) async throws {
        final class Deep: WorldDecks {
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on way: WorldWay) -> (height: Double, before: Float)?
            {
                (
                    522,
                    1
                )
            }
        }
        let line = Self.line(WorldLine(ways: [[Self.at(-300, 40), Self.at(300, 40)]]), width: 10.5)
        /// Points of the screen below the line's middle, all of them where it has its full colour (the outermost pixel is soft), and how many of the columns are blue there.
        func seen(_ p: WorldPicture, _ middle: CGPoint) -> [Int] {
            stride(from: -4.0, through: 4, by: 0.5)
                .map { y in p.colours(stride(from: 30.0, through: 150, by: 10).map { CGPoint(
                    x: middle.x - $0,
                    y: middle.y + y
                ) }).count { $0.z > 0.9 && $0.x < 0.1 } }
        }
        try await draw([line], pitch: pitch) { p, at in
            let s = seen(p, try at(0, 40, 0))
            #expect(s.allSatisfy { $0 == 13 }, "\(s)")
        }
        guard pitch <= 3 else { return }
        try await draw([line], pitch: pitch, decks: Deep()) { p, at in
            let s = seen(p, try at(0, 40, -18))
            #expect(s.allSatisfy { $0 == 0 }, "\(s)")
        }
    }

    /// 60 m over the ground on a bridge, and on the ground where it is a path.
    @Test func aBridgeCarriesTheLine() async throws {
        final class Bridge: WorldDecks {
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on way: WorldWay) -> (height: Double, before: Float)?
            {
                way == .rail && abs(toward.x) > abs(
                    toward.y
                ) ?
                    (
                        600,
                        1
                    ) : nil
            }
        }
        let bridge = Bridge(), way = WorldLine(ways: [[Self.at(-300, 40), Self.at(300, 40)]])
        for on in [WorldWay.rail, .path] {
            var way = way
            way.on = on
            try await draw([Self.line(way)], decks: bridge) { p, at in
                let high = p.colour(try at(-60, 40, 60)), low = p.colour(try at(-60, 40, 0))
                #expect(
                    (high.z > 0.9 && high.x < 0.1) == (on == .rail) && (low.z > 0.9 && low.x < 0.1) == (on == .path),
                    "\(on): \(high), \(low)"
                )
            }
        }
    }

    /// Dots: one at each period, nothing between them.
    @Test func dotsAreApart() async throws {
        try await draw(
            [Self.line(WorldLine(ways: [[Self.at(-200, -20), Self.at(200, -20)]]), width: 8, dash: [0.01, 3])],
            pitch: 20,
            zoom: 17
        ) { p, at in
            let y = try at(0, -20, 0).y,
                row = (20 ..< 380).map { p.colour(CGPoint(x: Double($0), y: y)).z - p.colour(CGPoint(
                    x: Double($0),
                    y: y
                )).x > 0.6 }
            let begun = zip(row, row.dropFirst()).count { !$0 && $1 }
            #expect(
                begun > 10 && begun < 18 && row.count { $0 } > 60 && row.count { !$0 } > 150,
                "\(begun), \(row.count { $0 })"
            )
        }
    }

    @Test func withoutLinesNothingIsKept() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let gpu = try #require(WorldGPU(device)), world = WorldContext(
            gpu: gpu,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        )
        let part = LinePart()
        let c = MapCamera(middle: Self.bern, zoom: 15, pitch: 50, bearing: 0, size: CGSize(width: 400, height: 800)),
            f = WorldFrame(
                c,
                anchor: LocalFrame(Self.bern),
                shift: 0
            )
        #expect(!part.prepare(f, world) && part.isSettled && gpu.arena.used == 0)
        part.lines = [Self.line(WorldLine(ways: [[Self.at(0, 0), Self.at(500, 0)]]))]
        #expect(part.prepare(f, world))
        for _ in 0 ..< 200 where !part.isSettled { try await Task.sleep(for: .milliseconds(5)); _ = part.prepare(
            f,
            world
        ) }
        #expect(part.isSettled)
        part.lines = []
        #expect(!part.prepare(f, world))
        gpu.arena.sweep(finished: .max)
        #expect(gpu.arena.used == 0)
    }
}
