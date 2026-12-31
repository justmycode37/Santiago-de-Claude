// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Synchronization
import Testing
@testable import Santiago

/// How the vehicles' models come and go: their memory, the frames that are lost, the files that cannot be read, and one shape that takes the place of another.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct TrafficModelsTests {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
    private static let bus = "post-solo"

    /// A flat land with a post of 8 × 8 m in its middle, and the vehicles on it: a bus stands beside the post, seen from the south.
    @MainActor private struct Scene {
        let part: TrafficPart, traffic = Traffic(), picture: WorldPicture, fleet: VehicleRoster, land = GridPart(
            bern,
            height: 540
        )
        var models: TrafficModels { part.models }
        /// How far east of the post the camera looks: at the bus.
        var middle = 14.0

        init(files: @escaping TrafficModels.Files = { VehicleRosterTests.file($0) }) async throws {
            let land = land, roster = try #require(VehicleRosterTests.fleet), part = TrafficPart(
                roster: { roster },
                files: files
            )
            let made =
                await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                        .appending(path: "no-world")))
                {
                    $0.add(land)
                    $0.add(part)
                }
            (self.part, fleet, picture) = (part, roster, try #require(made))
            #expect(picture.renderer.troubles == [])
            part.blend = { 1 }
        }

        func camera(_ zoom: Double = 18) -> MapCamera {
            let c = LocalFrame(bern).place(SIMD2(middle, 0))
            return picture.camera(c.latitude, c.longitude, zoom, 60)
        }
        /// From now on these are there, one behind the other.
        func show(_ trains: [[Traffic.Coach]]) {
            traffic.begin(round: bern)
            trains.forEach { traffic.add($0) }
            part.drive(traffic)
        }
        func coaches(_ formation: String, east: Double = 8, north: Double = 12, there: Double = 1,
                     flags: UInt32 = 0) throws -> [Traffic.Coach]
        {
            VehicleRosterTests.coaches(
                try #require(fleet.make(formation), "\(formation)"),
                east: east,
                north: north,
                sea: 540,
                there: there
            ).map { var c = $0; c.flags |= flags; return c }
        }
        /// Until all that is in the picture is there, and stands still.
        func comes(_ files: [String], at zoom: Double = 18, sourceLocation: SourceLocation = #_sourceLocation) async {
            #expect(
                await picture
                    .rest(camera(zoom)) { files.allSatisfy { f in
                        models.kinds.contains { $0.file == f && $0.state == .there }
                    } && !models.isMoving },
                sourceLocation: sourceLocation
            )
            for _ in 0 ..< 2 { await picture.draw(camera(zoom)) }
        }
        /// As on a map that stands still, until nobody has asked for a frame for a second. - Returns: whether it came to that
        func settles(at zoom: Double, within seconds: Double = 60) async -> Bool {
            var isWanted = true, since = ContinuousClock.now
            picture.renderer.wantsFrame = { isWanted = true }
            let began = since
            while began.duration(to: .now) < .seconds(seconds) {
                if isWanted {
                    (isWanted, since) = (false, .now)
                    await picture.draw(camera(zoom))
                } else if since.duration(to: .now) > .seconds(1),
                          !models.kinds.contains(where: { $0.state == .loading }) { return true }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return false
        }
        /// One car of each of these files, in three columns.
        func show(files: ArraySlice<String>) throws {
            show(try files.enumerated().map { i, f in
                let car = try #require(fleet.ofFile[f]?.values.min()), c = fleet.cars[car], look = VehicleMake.Look(
                    car: car,
                    isTurned: false,
                    width: c.width,
                    height: c.height
                )
                return VehicleRosterTests.coaches(
                    VehicleMake(parts: [c.length], width: c.width, cabs: 2, gap: 0, looks: [look]),
                    east: Double(i % 3) * 45 - 70,
                    north: Double(i / 3) * 8 - 30,
                    sea: 540
                )
            })
        }
        func state(_ file: String) -> TrafficModels.Kind.State? {
            models.kinds.first { $0.file == file }?.state
        }
        /// How many pieces the pages have on the graphics chip.
        var held: Int { models.pieces.count { $0 != nil } }

        func colour(_ east: Double, _ north: Double, _ up: Double) throws -> SIMD3<Double> {
            picture.colour(try point(
                east,
                north,
                up
            ))
        }
        func point(_ east: Double, _ north: Double, _ up: Double) throws -> CGPoint {
            let f = try #require(picture.renderer.frame), m = LocalFrame(bern).place(SIMD2(east, north))
            return try #require(f.point(f.metres(m, height: 540 + up)))
        }
        /// Along the side of something 5 m to both sides of a place, under its windows.
        func side(_ east: Double = 14) throws -> [SIMD3<Double>] {
            try stride(from: -5.0, through: 5, by: 0.5)
                .map { try colour(
                    east + $0,
                    10.7,
                    0.6
                ) }
        }
    }
    private static func apart(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> Double {
        zip(a, b).map { simd_distance(
            $0,
            $1
        ) }.reduce(0, +) / Double(a.count)
    }

    // MARK: Memory

    /// After a warning only what is in the picture is left: nothing at all where there is no vehicle, however long ago the last one was.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func whatIsNotInThePictureGoes() async throws {
        let s = try await Scene(), trains = ["sbb-giruno", "sbb-ic2000-8", "bvb-flexity-long", Self.bus]
        let files = Set(try trains.flatMap { f in
            try #require(s.fleet.make(f)).looks.map { s.fleet.cars[$0.car].file }
        })
        s.show(try trains.enumerated().map { try s.coaches($1, east: -100, north: 12 + Double($0) * 6) })
        await s.comes(Array(files), at: 16.3)
        #expect(s.held >= 1)
        // all that is there stays as long as it is seen
        let pages = s.models.kinds.reduce(0) { $0 + $1.pages.count }
        s.picture.renderer.shrink()
        #expect(files.allSatisfy { s.state($0) == .there } && s.models.kinds.reduce(0) { $0 + $1.pages.count } == pages)
        // only the bus is left in the picture
        let bus = try #require(files.first { $0 == "bus-post" })
        s.show([try s.coaches(Self.bus)])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        #expect(
            s.state(bus) == .there && files.count { s.state($0) == .there } == files.count,
            "without need nothing goes"
        )
        s.picture.renderer.shrink()
        #expect(s.state(bus) == .there && files.count { s.state($0) == .there } == 1 && s.held == 1)
        // and in a valley without any
        s.show([])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        s.picture.renderer.shrink()
        #expect(s.models.kinds.allSatisfy { $0.state == .none && $0.slice == nil } && s.held == 0)
        // back again it is read anew
        s.show([try s.coaches(Self.bus)])
        s.picture.renderer.gpu.arena.pause = 0
        await s.comes([bus])
        #expect(s.held == 1)
    }

    @concurrent private nonisolated static func pages(_ files: [String]) async -> [(file: String, pages: Int)] {
        files.compactMap { f in VehicleRosterTests.file(f).flatMap { try? VehicleModel($0) }.map { (
            f,
            $0.head.pages.count
        ) } }
    }

    /// The files with the most pages first, until these have so many more than there is room for.
    @MainActor private static func many(_ fleet: VehicleRoster, beyond: Int) async -> [String] {
        let all = await pages(fleet.ofFile.keys.sorted()).sorted { ($1.pages, $0.file) < ($0.pages, $1.file) }
        var sum = 0
        return all.prefix { sum += $0.pages; return sum <= VehicleModel.pieces * VehicleModel.layers + beyond }
            .map(\.file)
    }

    /// The pages have so much room and no more: who has not been seen for a while makes room for who comes, and until then nothing is missing.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func aFullTextureMakesRoom() async throws {
        let s = try await Scene()
        s.models.idle = 0.2
        let many = await Self.many(s.fleet, beyond: 12)
        // in two halves, one after the other: more than there is room for
        let half = many.count / 2
        for part in [many[..<half], many[half...]] {
            try s.show(files: part)
            #expect(await s.picture.rest(s.camera(16.5), within: 60) {
                s.picture.renderer.gpu.arena.pause = 0
                return part.allSatisfy { s.state($0) == .there } && !s.models.isMoving
            }, "\(part.filter { s.state($0) != .there })")
            #expect(s.held <= VehicleModel.pieces)
            // (no layer is given twice)
            let taken = s.models.kinds.flatMap(\.pages)
            #expect(Set(taken).count == taken.count)
        }
    }

    /// More kinds in the picture than there is room for, on a map that stands still: those without room stay plain shapes and are read once, not every two seconds, and nobody asks for frames. When others are gone they come.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func whatHasNoRoomIsReadOnce() async throws {
        let s = try await Scene(), many = await Self.many(s.fleet, beyond: 12)
        s.models.idle = 0.2
        try s.show(files: many[...])
        #expect(await s.settles(at: 16.5))
        let left = many.filter { s.state($0) != .there }, reads = s.models.kinds.reduce(0) { $0 + $1.reads }
        #expect(
            (1 ... 12).contains(left.count) && left.allSatisfy { s.state($0) == TrafficModels.Kind.State.none } && s
                .held == VehicleModel.pieces,
            "\(left)"
        )
        #expect(s.models.kinds.allSatisfy { $0.reads <= 2 } && reads <= many.count + 4, "\(reads) of \(many.count)")
        #expect(s.part.counts.whole + s.part.counts.simple + s.part.counts.plain == many.count)
        // (later the fingers move the map a little: that is no reason to read it all again)
        s.picture.renderer.gpu.arena.pause = 0
        for _ in 0 ..< 20 { await s.picture.draw(s.camera(16.5)) }
        #expect(await s.settles(at: 16.5))
        #expect(s.models.kinds.reduce(0) { $0 + $1.reads } == reads)
        try s.show(files: left[...])
        #expect(await s.picture
            .rest(s.camera(16.5), within: 60) { left.allSatisfy { s.state($0) == .there } && !s.models.isMoving })
    }

    /// The map goes to sleep or gets flat, or the system is short of memory, while a file is being read: nobody waits for it any more, and it takes nothing and asks for nothing.
    @MainActor @Test(
        .enabled(if: VehicleRosterTests.hasModels, "this graphics chip cannot read the models"),
        arguments: [false, true]
    ) func whatIsBeingReadIsLeft(isFlat: Bool) async throws {
        let s = try await Scene(files: { Thread.sleep(forTimeInterval: 0.3); return VehicleRosterTests.file($0) })
        s.show([try s.coaches(Self.bus)])
        let file = try #require(s.fleet.make(Self.bus)).looks.map { s.fleet.cars[$0.car].file }[0],
            blend = s.picture.renderer.blend
        await s.picture.draw(s.camera())
        #expect(s.state(file) == .loading)
        if isFlat { s.picture.renderer.blend = 0 } else {
            s.show([])
            await s.picture.draw(s.camera())
        }
        s.picture.renderer.shrink()
        #expect(s.state(file) == TrafficModels.Kind.State.none)
        var asked = 0
        s.picture.renderer.wantsFrame = { asked += 1 }
        try await Task.sleep(for: .seconds(1.2))
        #expect(
            s.models.kinds.allSatisfy { $0.state == .none && $0.slice == nil } && s.held == 0 && asked == 0,
            "\(asked)"
        )
        // seen again it is read anew, at once
        s.picture.renderer.blend = blend
        s.show([try s.coaches(Self.bus)])
        await s.comes([file])
    }

    /// Nothing is made in a frame: the table goes round in a few buffers, and a page at most is copied.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func aFrameMakesNothingAndCopiesOnePage() async throws {
        let s = try await Scene()
        s.show(try ["sbb-giruno", "sbb-ic2000-8", Self.bus].enumerated().map { try s.coaches(
            $1,
            east: -100,
            north: 12 + Double($0) * 6
        ) })
        var tables: Set<ObjectIdentifier> = [], copied = 0, most = 0
        #expect(await s.picture.rest(s.camera(16.3)) {
            if let t = s.models.table { tables.insert(ObjectIdentifier(t)) }
            let now = s.models.kinds.reduce(0) { $0 + $1.made.count }
            (most, copied) = (max(most, now - copied), now)
            return s.models.kinds.count { $0.state == .there } >= 3 && !s.models.isMoving
        })
        #expect(
            tables.count > 1 && tables.count <= 4 && copied >= 3 && most == 1,
            "\(tables.count) tables, \(copied) pages, \(most) at once"
        )
    }

    // MARK: When something goes wrong

    /// What a lost frame was to copy is read once more; meanwhile the bus is a plain one, and not gone.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func aLostFrameIsReadOnceMore() async throws {
        let s = try await Scene()
        s.show([])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        let ground = try s.side()
        s.show([try s.coaches(Self.bus)])
        let file = try #require(s.fleet.make(Self.bus)).looks.map { s.fleet.cars[$0.car].file }[0]
        await s.picture.draw(s.camera())
        let grey = try s.side()
        #expect(Self.apart(grey, ground) > 0.1)
        await s.comes([file])
        let yellow = try s.side(), kind = try #require(s.models.kinds.first { $0.file == file })
        #expect(Self.apart(yellow, grey) > 0.15 && kind.made.count == kind.pages.count)
        s.picture.renderer.gpu.ring.lose(kind.made[0])
        s.picture.renderer.gpu.arena.pause = 1000
        await s.picture.draw(s.camera())
        #expect(kind.state == TrafficModels.Kind.State.none)
        #expect(Self.apart(try s.side(), grey) < 0.02)
        s.picture.renderer.gpu.arena.pause = 0
        await s.comes([file])
        #expect(Self.apart(try s.side(), yellow) < 0.02)
    }

    /// A file that is not there or is damaged: its vehicles are plain shapes in their line's colour, and nothing asks for frames.
    @MainActor @Test(
        .enabled(if: VehicleRosterTests.hasModels, "this graphics chip cannot read the models"),
        arguments: [false, true]
    ) func aBrokenFileIsAPlainShape(isThere: Bool) async throws {
        let s = try await Scene(files: { isThere ? VehicleRosterTests.file($0).map { $0.prefix($0.count / 2) } : nil })
        s.show([try s.coaches(Self.bus)])
        let file = try #require(s.fleet.make(Self.bus)).looks.map { s.fleet.cars[$0.car].file }[0]
        await s.picture.draw(s.camera())
        let waiting = try s.side()
        #expect(await s.picture.rest(s.camera()) { s.state(file) == .broken })
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        #expect(!s.models.isMoving && s.held == 0)
        // (grey as long as it may still come, then the line's blue)
        func blue(_ c: [SIMD3<Double>]) -> Double {
            c.map { $0.z - $0.x }.reduce(0, +) / Double(c.count)
        }
        let plain = blue(try s.side())
        #expect(abs(blue(waiting)) < 0.05 && plain > 0.12, "\(blue(waiting)) \(plain)")
    }

    /// What could not be read once is read again after a while, also when nobody leaves the map; meanwhile its cars stay in their line's colour. A file of something else is not asked for again.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func aBrokenFileIsTriedAgain() async throws {
        final class Disk: Sendable { let gives = Mutex<String?>(nil) }
        let disk = Disk(),
            s = try await Scene(files: { name in
                disk.gives.withLock { $0 }.flatMap { VehicleRosterTests.file($0.isEmpty ? name : $0) }
            })
        s.show([try s.coaches(Self.bus)])
        let file = try #require(s.fleet.make(Self.bus)).looks.map { s.fleet.cars[$0.car].file }[0],
            kind = try #require(s.models.kinds.first { $0.file == file })
        func blue() throws -> Double {
            let c = try s.side(); return c.map { $0.z - $0.x }
                .reduce(0, +) / Double(c.count)
        }
        #expect(await s.picture.rest(s.camera()) { kind.state == .broken })
        for _ in 0 ..< 3 { await s.picture.draw(s.camera()) }
        #expect(kind.state == .broken && kind.reads == 1, "not in each frame")
        s.models.again = 0
        s.picture.renderer.gpu.arena.pause = 0
        var least = Double.infinity
        #expect(try await s.picture.rest(s.camera()) { least = min(least, try blue()); return kind.reads > 4 })
        #expect(least > 0.12, "never grey between two tries: \(least)")
        disk.gives.withLock { $0 = "" }
        await s.comes([file])
        // (another's file under this name)
        let other = try await Scene(files: { _ in VehicleRosterTests.file("vbz-cobra") })
        other.models.again = 0
        other.show([try other.coaches(Self.bus)])
        #expect(await other.picture.rest(other.camera()) { other.state(file) == .broken })
        for _ in 0 ..< 5 { await other.picture.draw(other.camera()) }
        #expect(other.models.kinds.first { $0.file == file }?.reads == 1)
    }

    // MARK: Behind something, and between two shapes

    /// One with a model is the same behind a house as in the open, half of it, more with Increase Contrast; and in the open as faint as it is to be.
    @MainActor @Test(
        .enabled(if: VehicleRosterTests.hasModels, "this graphics chip cannot read the models"),
        arguments: [false, true]
    ) func behindAHouseAModelIsPale(isDark: Bool) async throws {
        var s = try await Scene()
        let train = "sbb-ic2000-8"
        // (some coaches of it: its engine is out of the picture)
        s.middle = 0
        s.picture.renderer.context.look = isDark ? .dark : .light
        /// Where the post stands before it, from its wheels to its roof.
        func behind() throws -> [SIMD3<Double>] {
            try stride(from: -3.0, through: 3, by: 0.5).flatMap { x in try stride(
                from: 0.4,
                through: 4.2,
                by: 0.2
            ).map { try s.colour(x, 10.6, $0) } }
        }
        func look(_ there: Double = 1, _ flags: UInt32 = 0,
                  isModel: Bool = true) async throws
            -> (hidden: SIMD3<Double>, behind: [SIMD3<Double>], open: [SIMD3<Double>])
        {
            s
                .show([try s.coaches(train, east: -100, there: there, flags: flags)
                        .map { var c = $0; if !isModel { c.flags &= 0xffff }; return c }])
            for _ in 0 ..< 3 { await s.picture.draw(s.camera()) }
            return (try s.colour(0, 12, 1), try behind(), try s.side(-20))
        }
        s.show([])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        let post = try s.colour(0, 12, 1), wall = try behind(), ground = try s.side(-20)
        s.show([try s.coaches(train, east: -100)])
        await s.comes(["sbb-ic2000"])
        let all = try await look(), plain = try await look(isModel: false)
        // hidden it is the model, too, with all it has: half of what is seen without the post (but for the finest lines: two samples have less of them than four)
        s.land.hasPost = false
        let free = try await look()
        s.land.hasPost = true
        let half_ = zip(all.behind, wall).map { 2 * $0 - $1 }
        #expect(
            simd_distance(all.hidden, post) > 0.03 && Self.apart(half_, free.behind) < 0.06,
            "\(Self.apart(half_, free.behind))"
        )
        #expect(Self.apart(all.behind, plain.behind) > 0.05, "\(Self.apart(all.behind, plain.behind))")
        #expect(Self.apart(all.open, ground) > 0.15 && Self.apart(all.open, plain.open) > 0.1)
        // not heard of: half of it in the open, and as strong as the others behind something; one that steps back is faint in both
        let faded = try await look(0.5, Traffic.Coach.faded), aside = try await look(0.25, Traffic.Coach.aside)
        #expect(simd_distance(faded.hidden, all.hidden) < 0.02)
        let half = Self.apart(faded.open, ground) / Self.apart(all.open, ground), quarter = Self.apart(
            aside.open,
            ground
        ) / Self.apart(all.open, ground)
        #expect(
            (0.3 ... 0.75).contains(half) && (0.1 ... 0.45).contains(quarter) && quarter < half,
            "\(half) \(quarter)"
        )
        #expect(simd_distance(aside.hidden, post) < 0.6 * simd_distance(all.hidden, post))
        s.picture.renderer.context.look.strong = true
        let strong = try await look()
        #expect(simd_distance(strong.hidden, post) > 1.2 * simd_distance(all.hidden, post) && Self.apart(
            strong.open,
            all.open
        ) < 0.02)
    }

    /// Coming nearer it gets its own shape, and then all of it, without a jump: from one frame to the next hardly anything changes, and nothing of the ground shines through.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func oneShapeTakesThePlaceOfAnother() async throws {
        let s = try await Scene(),
            file = try #require(s.fleet.make(Self.bus)).looks.map { s.fleet.cars[$0.car].file }[0]
        s.show([])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera()) }
        // (the whole side's colour: single places wander over the edges of windows and wheels as the bus gets larger, whatever its shape is)
        func band() throws -> [SIMD3<Double>] {
            let all = s.picture.colours(try stride(from: 8.5, through: 19.5, by: 0.1).flatMap { x in try stride(
                from: 0.5,
                through: 2.7,
                by: 0.1
            ).map { try s.point(x, 10.72, $0) } })
            return [all.reduce(.zero, +) / Double(all.count)]
        }
        let ground = try band()
        s.show([try s.coaches(Self.bus)])
        await s.comes([file])
        var before: [SIMD3<Double>]?, most = 0.0, seen: Set<String> = [], mixed = 0
        // (4.5 pixels a metre are at zoom 16.9 here, 17 at 18.8)
        for zoom in stride(from: 16.4, through: 19.2, by: 0.02) {
            await s.picture.draw(s.camera(zoom))
            let c = s.part.counts, now = try band()
            seen.insert("\(c.whole) \(c.simple) \(c.plain)")
            if s.part.isBetween { mixed += 1 }
            if let before { most = max(most, Self.apart(now, before)) }
            #expect(Self.apart(now, ground) > 0.2, "\(zoom)")
            before = now
        }
        #expect(seen == ["0 0 1", "0 1 0", "1 0 0"] && mixed > 10, "\(seen) \(mixed)")
        // (a row of pixels more or less on its side is up to a tenth from far away, also while its shape stays the same; grey to yellow would be 0.3)
        #expect(most < 0.12, "\(most)")
    }

    /// A cabin that is a plain box hangs on a dark bar, whatever its line's colour is; its model has an arm of its own, and no bar beside it.
    @MainActor @Test(
        .enabled(if: VehicleRosterTests.hasModels, "this graphics chip cannot read the models"),
        arguments: [false, true]
    ) func aCabinHangsOnOneBar(isRead: Bool) async throws {
        var s = try await Scene(files: { isRead ? VehicleRosterTests.file($0) : nil })
        let make = try #require(s.fleet.make("neutral-gondola")), file = s.fleet.cars[make.looks[0].car].file
        s.middle = 14
        var cabin = try #require(try s.coaches("neutral-gondola", east: 14 - make.parts[0] / 2).first)
        cabin.link = -1
        // (8 m of it stand over the roof: no model's arm is as long)
        let m = (cabin.rear + cabin.front) / 2 + SIMD3(0, 0, cabin.height), t = SIMD3<Float>(0.2, 0, 0)
        s.show([[
            cabin,
            Traffic
                .Coach(rear: m - t, width: 0.4, front: m + t, height: 8, colour: cabin.colour,
                       flags: cabin.flags & 0xffff | Traffic.Coach.joint, before: cabin.before)
        ]])
        func bar() throws -> SIMD3<Double> {
            try s.colour(14, 12, Double(cabin.height) + 7)
        }
        s.show([])
        for _ in 0 ..< 2 { await s.picture.draw(s.camera(20)) }
        let land = try bar()
        s.show([[
            cabin,
            Traffic
                .Coach(rear: m - t, width: 0.4, front: m + t, height: 8, colour: cabin.colour,
                       flags: cabin.flags & 0xffff | Traffic.Coach.joint, before: cabin.before)
        ]])
        if isRead { await s.comes([file], at: 20) } else {
            #expect(await s.picture.rest(s.camera(20)) { s.state(file) == .broken })
            for _ in 0 ..< 2 { await s.picture.draw(s.camera(20)) }
        }
        let c = s.part.counts, there = try bar()
        if isRead {
            #expect(
                c.whole == 1 && c.simple + c.plain == 0 && simd_distance(there, land) < 0.02,
                "\(c) \(there) \(land)"
            )
        } else {
            #expect(
                c.whole + c.simple == 0 && c.plain == 2 && there.max() - there.min() < 0.05 && there
                    .max() < 0.45 && simd_distance(
                        there,
                        land
                    ) > 0.2,
                "\(c) \(there) \(land)"
            )
        }
        // (from afar the cabin is a box, and hangs on its bar)
        for _ in 0 ..< 2 { await s.picture.draw(s.camera(15.5)) }
        #expect(s.part.counts.plain == 2, "\(s.part.counts)")
    }

    /// Too many: from larger on they have their shapes, a little more in each frame, until there is room; and it comes to rest.
    @Test func aFullStationGetsSimplerLittleByLittle() {
        for many in [0.5, 0.8, 1.5, 4, 20] {
            var r = ModelReach(), sizes = (0 ..< 400).map { Float(40) / (1 + Float($0) * 0.05) }, frames = 0
            func used() -> Double {
                sizes.reduce(0) { $0 + Double(r.share($1, 4.5)) } / 200 * many
            }
            func settle() {
                frames = 0; while frames < 1000 { let u = used(); guard r.next(u) else { return }; frames += 1 }
            }
            settle()
            #expect(frames < 200 && used() <= 0.92, "\(many): \(frames) frames, \(used())")
            // half of them go: it comes back
            sizes = sizes.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
            settle()
            #expect(frames < 400 && (r.by == 1 || used() > 0.6), "\(many): \(frames) frames, \(used()) at \(r.by)")
        }
        #expect(ModelReach().share(4.5, 4.5) == 0 && ModelReach().share(5.2, 4.5) == 1)
    }

    /// A train that leads away from the eye: its first coach is large and its last small. All of it gets its model in the same moment, near or far, and also where the draws or the triangles are used up in the middle of it.
    @MainActor @Test(
        .enabled(if: VehicleRosterTests.hasModels, "this graphics chip cannot read the models"),
        arguments: [
            "sbb-ic2000-8",
            "sbb-giruno"
        ]
    ) func aLongTrainIsAllOneThing(name: String) async throws {
        let s = try await Scene(), make = try #require(s.fleet.make(name)),
            files = Array(Set(make.looks.map { s.fleet.cars[$0.car].file })), n = make.parts.count
        s.show([try s.coaches(name, east: -20)])
        await s.comes(files, at: 17)
        let c = LocalFrame(Self.bern).place(SIMD2(20, 12))
        func camera(_ zoom: Double) -> MapCamera {
            s.picture.camera(c.latitude, c.longitude, zoom, 70, 90)
        }
        func isHalf() -> Bool {
            let c = s.part.counts; return c.plain > 0 && c.whole + c.simple > 0
        }
        var halves: [Double] = [], seen: Set<Bool> = [], most = 0
        for zoom in stride(from: 15.0, through: 19, by: 0.02) {
            await s.picture.draw(camera(zoom))
            let c = s.part.counts
            most = max(most, c.plain + c.whole + c.simple)
            if isHalf() { halves.append(zoom) }
            if !s.part.isBetween { seen.insert(c.plain > 0) }
        }
        #expect(
            halves.isEmpty && seen == [false, true] && most == n,
            "\(halves.count): \(halves.prefix(3)), \(most) of \(n)"
        )
        // so many draws are left, from none to plenty
        for _ in 0 ..< 3 { await s.picture.draw(camera(17.4)) }
        let world = s.picture.renderer.context, frame = try #require(s.picture.renderer.frame)
        var kinds: Set<Bool> = [], few: [Int] = []
        for left in 0 ... 40 {
            world.begin()
            world.calls = world.quality.calls - left
            _ = s.part.prepare(frame, world)
            kinds.insert(s.part.counts.plain > 0)
            if isHalf() { few.append(left) }
        }
        #expect(few.isEmpty && kinds.contains(false), "\(few)")
        // and so many trains of its kind that there are not triangles for all: each is one thing
        s.show(try (0 ..< 24).map { try s.coaches(name, east: -20, north: 12 + Double($0) * 5) })
        await s.picture.draw(camera(17.4))
        #expect(s.part.counts.plain % n == 0 || s.part.isBetween, "\(s.part.counts)")
    }

    /// The map lets go of the vehicles only once they are drawn here: not before it has handed any over, not while there are too many, and again a moment after that.
    @MainActor @Test func theMapDrawsThemUntilTheyAreDrawn() async throws {
        let s = try await Scene()
        var heard: [Double] = []
        s.part.gives = { heard.append(s.part.share) }
        await s.picture.draw(s.camera())
        #expect(s.part.share == 0 && !heard.contains(1), "none has been handed over: \(heard)")
        let bus = try s.coaches(Self.bus)
        s.show([bus])
        #expect(s.part.share == 0, "not before they are in a frame")
        await s.picture.draw(s.camera())
        #expect(s.part.share == 1 && heard.last == 1)
        // (nobody on the road for a while: that is no reason to change hands)
        s.show([])
        await s.picture.draw(s.camera())
        #expect(s.part.share == 1)
        s.show(Array(repeating: bus, count: 0x4000 / bus.count + 1))
        await s.picture.draw(s.camera())
        #expect(s.part.share == 0 && heard.last == 0, "too many: the map has them")
        s.show([bus])
        #expect(await s.picture.rest(s.camera(), within: 20) { s.part.share == 1 })
        #expect(heard.last == 1 && s.part.canDraw)
    }

    /// Where the draws are nearly used up the vehicles make do with what is left, as plain shapes: none is missing.
    @MainActor @Test(.enabled(
        if: VehicleRosterTests.hasModels,
        "this graphics chip cannot read the models"
    )) func withFewDrawsLeftTheyArePlainer() async throws {
        let s = try await Scene(),
            kinds = s.fleet.formations.filter { (s.fleet.make($0)?.length ?? 999) < 40 }.enumerated()
            .filter { $0.offset % 8 == 0 }.prefix(16).map(\.element)
        s.show(try kinds.enumerated().map { try s.coaches(
            $1,
            east: Double($0 % 2) * 45 - 45,
            north: Double($0 / 2) * 8 - 20
        ) })
        let camera = s.camera(17.8), world = s.picture.renderer.context
        #expect(await s.picture
            .rest(camera) { s.models.kinds.count { $0.state == .there } >= kinds.count && !s.models.isMoving })
        let all = s.part.counts, frame = try #require(s.picture.renderer.frame)
        #expect(all.whole + all.simple > 16 && world.vehicleCalls > 16)
        world.begin()
        world.calls = world.quality.calls - 24
        _ = s.part.prepare(frame, world)
        #expect(world.calls <= world.quality.calls)
        #expect(s.part.counts.whole + s.part.counts.simple < all.whole + all.simple && s.part.counts.whole + s.part
            .counts.simple + s.part.counts.plain == all.whole + all.simple + all.plain)
    }
}
