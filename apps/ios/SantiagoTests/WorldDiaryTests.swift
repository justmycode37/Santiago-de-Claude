// LOGIC_TEST
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Santiago

/// What the map in 3D did on this iPhone, and when it goes flat by itself.
struct WorldDiaryTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "world-diary-\(UUID())")!
    }
    private var feed: TileFeed { TileFeed(
        folder: FileManager.default.temporaryDirectory.appending(path: "diary-\(UUID())"),
        fetch: { _ in (Data(), 404) }
    ) }

    /// The app goes while 3D is on the screen: the next start knows it, once.
    @MainActor @Test func aFallIsKnownAtTheNextStartOnce() {
        let d = defaults(), watch = WorldWatch(d)
        #expect(WorldDiary.start(in: d) == .asChosen, "there was no 3D yet")
        watch.frame(10, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: false)
        #expect(WorldDiary.last(in: d)?.isOpen == true, "from the first frame on")
        #expect(WorldDiary.start(in: d) == .flatOnce)
        #expect(WorldDiary.start(in: d) == .asChosen)
        #expect(WorldDiary.last(in: d)?.line.contains("ended unexpectedly") == true)
    }

    /// One fall may be an empty battery: only the second in a row switches the setting off, and a good time in 3D between them counts.
    @MainActor @Test func onlyTheSecondFallInARowSwitches3DOff() {
        let d = defaults()
        func use(_ seconds: Double, falls: Bool) -> WorldDiary.Start {
            let watch = WorldWatch(d), now = CACurrentMediaTime()
            watch.frame(now - seconds, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
            if !falls { watch.close() }
            return WorldDiary.start(in: d)
        }
        #expect(use(60, falls: true) == .flatOnce)
        #expect(use(60, falls: true) == .off)
        #expect(use(60, falls: true) == .flatOnce, "switched on again it begins anew")
        #expect(use(60, falls: false) == .asChosen)
        #expect(use(60, falls: true) == .flatOnce, "there was a good time between")
        #expect(use(3, falls: false) == .asChosen)
        #expect(use(60, falls: true) == .off, "a moment is none")
    }

    /// Flat again, on another page or in the background: nothing has happened when the app goes then.
    @MainActor @Test func whoeverLeavesHasNotFallen() {
        let d = defaults(), watch = WorldWatch(d)
        watch.frame(10, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        watch.close()
        #expect(WorldDiary.start(in: d) == .asChosen)
        #expect(WorldDiary.last(in: d)?.line.contains("ended") == false)
        watch.isAway = true
        watch.frame(15, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        #expect(WorldDiary.start(in: d) == .asChosen, "swiped away in the app switcher, where the map goes on moving")
        watch.isAway = false
        // …and back in it, it may fall again
        watch.frame(20, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        #expect(WorldDiary.start(in: d) == .flatOnce)
    }

    /// An update ends the app, too.
    @MainActor @Test func anUpdateIsNoFall() {
        let d = defaults(), watch = WorldWatch(d)
        watch.frame(10, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        #expect(WorldDiary.start(in: d, build: "9.9 (999)") == .asChosen)
        #expect(WorldDiary.start(in: d) == .asChosen, "nor later")
    }

    /// The first picture is there once nothing is on its way; what was left before is not counted.
    @MainActor @Test func theFirstPictureIsTimed() async throws {
        let d = defaults(), watch = WorldWatch(d), feed = feed
        watch.wanted(100)
        watch.frame(102, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: false)
        watch.frame(103, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        await watch.settling?.value
        #expect(watch.diary.loaded == 3 && watch.diary.came == 3)
        let other = WorldWatch(defaults())
        other.wanted(100)
        other.frame(103, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: true)
        let settling = try #require(other.settling)
        other.close()
        await settling.value
        #expect(other.diary.loaded == nil)
    }

    @MainActor @Test func theNumbersAreThePhones() {
        let d = defaults(), watch = WorldWatch(d)
        for i in 0 ..< 100 { watch.frame(
            10 + Double(i) / 60,
            interval: i % 10 == 0 ? 0.05 : 1 / 60,
            due: 1 / 60,
            budget: Budget(),
            lost: 2,
            feed: feed,
            isWhole: true
        ) }
        watch.warned()
        watch.close()
        let n = watch.diary
        #expect(n.frames == 100 && n.late == 10 && n.longest == 0.05 && n.lost == 2 && n.warnings == 1)
        #expect(n.memory > 1_000_000 && WorldDiary.last(in: d) == n)
        #expect(n.line.contains("10.0 % of 100 frames late · longest 50 ms"))
    }

    /// It is written down ever more seldom, and at once when something happens: the mark is there from the first frame on, and after a fall little is missing.
    @MainActor @Test func itIsWrittenSeldomAndInTime() {
        let d = defaults(), watch = WorldWatch(d), feed = feed, from = CACurrentMediaTime() - 1000
        var written: [Double] = []
        for i in 0 ... 300 {
            let t = Double(i)
            watch.frame(from + t, interval: nil, due: 1 / 60, budget: Budget(), lost: 0, feed: feed, isWhole: false)
            let seen = WorldDiary.last(in: d)?.seen ?? -1
            if seen != written.last { written.append(seen) }
            #expect(t - seen <= max(8, min(t / 2 + 4, DiaryPace.most + 4)), "after \(t) s")
        }
        #expect(written.first == 0 && written.count < 30, "\(written)") // (9, and one more whenever the memory grows)
        #expect(WorldDiary.last(in: d)?.isOpen == true)
        // (what the next start begins with does not wait)
        watch.frame(
            from + 300,
            interval: nil,
            due: 1 / 60,
            budget: Budget(room: 600),
            lost: 0,
            feed: feed,
            isWhole: false
        )
        #expect(WorldDiary.last(in: d)?.room == 600)
        watch.heated()
        #expect(WorldDiary.last(in: d) == watch.diary && watch.diary.seen > 900)
        watch.close()
        #expect(WorldDiary.last(in: d) == watch.diary && !watch.diary.isOpen)
        let was = watch.diary
        watch.heated()
        #expect(watch.diary == was, "3D is not on the screen")
    }

    /// Much more memory than was written down is written at once.
    @Test func muchMemoryIsWrittenAtOnce() {
        var p = DiaryPace()
        p.begin()
        p.wrote(0, memory: 100 << 20)
        #expect(!p.isDue(2, memory: 163 << 20))
        #expect(p.isDue(2, memory: 164 << 20))
        p.wrote(2, memory: 164 << 20)
        #expect(!p.isDue(4, memory: 170 << 20) && p.isDue(5, memory: 170 << 20))
        p.wrote(5, memory: 170 << 20)
        #expect(!p.isDue(10, memory: 170 << 20) && p.isDue(11, memory: 170 << 20))
        // opened again it begins anew
        p.begin()
        p.wrote(20, memory: 170 << 20)
        #expect(p.isDue(23, memory: 170 << 20))
    }

    /// Late with the least detail, for long: only then.
    @Test func thePhoneIsGivenTime() {
        func run(_ seconds: Double, late: Int, isLeast: Bool) -> Bool {
            var p = WorldPatience(), isEnough = false, t = 0.0, i = 0
            while t < seconds {
                let interval = i % 10 < late ? 0.04 : 1 / 60
                isEnough = p.frame(interval: interval, due: 1 / 60, isLeast: isLeast) || isEnough
                t += interval
                i += 1
            }
            return isEnough
        }
        #expect(!run(60, late: 10, isLeast: false), "detail goes first")
        #expect(!run(9, late: 10, isLeast: true))
        #expect(run(11, late: 4, isLeast: true))
        #expect(!run(60, late: 2, isLeast: true), "one in five late is seen, but is no reason")
    }

    /// A screen of 120 Hz while the camera goes along with a vehicle, 60 times a second: nothing is late, no detail goes, and the map stays in 3D.
    @Test func followingIsNotSlow() {
        func run(asked: Double) -> (step: Int, isEnough: Bool) {
            var b = Budget(), p = WorldPatience(), isEnough = false
            let due = Budget.due(screen: 1 / 120, asked: asked)
            for _ in 0 ..< 60 * 30 {
                b.frame(interval: 1 / 60, due: due)
                isEnough = p.frame(interval: 1 / 60, due: due, isLeast: b.isLeast) || isEnough
            }
            return (b.step, isEnough)
        }
        let along = run(asked: 1 / 60), finger = run(asked: 0)
        #expect(along.step == 0 && !along.isEnough)
        #expect(finger.step == Budget.steps.count - 1 && finger.isEnough, "a finger asks for all the screen can do")
        #expect(Budget.due(screen: nil, asked: 0) == 1 / 60 && Budget.due(screen: 1 / 60, asked: 1 / 120) == 1 / 60)
    }

    /// Something that is not there at once: houses on their way.
    @MainActor private final class Slow: WorldPart {
        var isReady = false, isBare = false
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

    /// The flat map stays until the houses are there, too; then all of it grows out of it.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theWorldComesWhenItIsReady() async throws {
        let slow = Slow(), made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))); $0.add(slow) }
        let p = try #require(made), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50),
            full = WorldFrame.rise(pitch: 50)
        var isHeld = true
        (r.fades, r.isHeld) = (true, { isHeld })
        for _ in 0 ..< 5 { await p.draw(camera) }
        #expect(r.blend == 0)
        slow.isReady = true
        await p.draw(camera)
        #expect(r.blend == 0, "not under a finger")
        isHeld = false
        var rises: [Double] = []
        for _ in 0 ..< 400 where rises.last ?? 0 < full {
            await p.draw(camera)
            if r.blend > 0 { rises.append(r.frame?.rise ?? 0) }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(r.blend == 1 && rises.last == full)
        #expect(rises.first ?? 1 < 0.1 && rises == rises.sorted() && rises.count > 5)
        // Nobody waits for ever.
        let never = Slow(), other = await WorldPicture(feed: feed) { $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))); $0.add(never) }
        let o = try #require(other)
        (o.renderer.fades, o.renderer.entry.waits) = (true, 0.2)
        let came = await o.rest(camera) { o.renderer.blend == 1 }
        #expect(came)
    }

    /// While the photos are on their way the flat map is all there is, and can be moved. The world comes with those of where the map is then, flat, and grows.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theMapMovesWhileTheWorldWaits() async throws {
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "diary-\(UUID())"),
            fetch: { _ in try await Task.sleep(for: .seconds(600)); return (Data(), 404) }
        )
        let slow = Slow(), made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))); $0.add(slow) }
        let p = try #require(made), r = p.renderer, photos = feed.add(PhotoSource()) { _, _ in }
        var covered: [Bool] = []
        (r.fades, r.entry.waits, r.covering, slow.isBare) = (true, 0.1, { covered.append($0) }, true)
        feed.want(photos, [.init(key: TileKey(7, 66, 45), rank: 0)])
        #expect(await p.rest(p.camera(46.6, 7.9, 15, 50), within: 60) { feed.isBusy })
        // (more than the second after which nothing would be waited for)
        for i in 0 ..< 100 {
            await p.draw(p.camera(46.6, 7.9 + Double(i) * 0.0005, 15 + Double(i) / 200, 50))
            try #require(r.blend == 0, "the flat map is what is seen, and what a finger finds")
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(covered.isEmpty)
        slow.isBare = false
        let there = p.camera(46.6, 7.95, 15.5, 50), full = WorldFrame.rise(pitch: 50)
        var rises: [Double] = []
        for _ in 0 ..< 400 where rises.last ?? 0 < full {
            await p.draw(there)
            if r.blend > 0 { rises.append(r.frame?.rise ?? 0) }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(r.blend == 1 && rises.last == full && rises.first ?? 1 < 0.1 && rises == rises.sorted() && rises
            .count > 5)
        #expect(await p.rest(there, within: 60) { covered == [true] })
        feed.rest()
    }

    /// The pictures of the ground come while the flat map is seen still, so the world does not have to wait for its last second.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func thePhotosComeBeforeTheWorldDoes() async throws {
        // (the service answers, but has no picture of this place: a page of nothing is one, too)
        let known = PhotoSource().proof(TileKey(7, 66, 45))
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "diary-\(UUID())"),
            fetch: { $0 == known ? (Data([0xff, 0xd8]), 200) : (Data(), 404) }
        )
        let land = LandPart(), made = await WorldPicture(feed: feed) { $0.add(land); $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))) }
        let p = try #require(made), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 30)
        r.context.look.satellite = true
        (r.fades, r.entry.waits, r.entry.most) = (true, 1000, 1000)
        await p.draw(camera)
        #expect(r.blend == 0 && land.isBare)
        #expect(
            await p.rest(camera, within: 60) { r.blend == 1 },
            "it is there because its pictures are: both limits are far away"
        )
    }

    /// What takes the most memory is made before anything is seen: the app may go then, too, and must not begin in 3D again and again.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theNetIsThereWhileTheWorldLoads() async throws {
        let d = defaults(), made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))); $0.add(Slow()) }
        let p = try #require(made), r = p.renderer
        (r.fades, r.watch) = (true, WorldWatch(d))
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        #expect(r.blend == 0 && WorldDiary.last(in: d)?.isOpen == true)
        await p.draw(p.camera(46.6, 7.9, 15, 0))
        #expect(WorldDiary.last(in: d)?.isOpen == false, "the map was laid flat before the world came")
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        r.watch?.isAway = true
        #expect(WorldDiary.last(in: d)?.isOpen == false, "the app went to the background meanwhile")
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        #expect(WorldDiary.last(in: d)?.isOpen == false)
        r.watch?.isAway = false
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        #expect(WorldDiary.start(in: d) == .flatOnce)
    }

    /// With Reduce Motion the world fades in as high as it is.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func nothingGrowsWithReduceMotion() async throws {
        let made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(latitude: 46.6, longitude: 7.9))) }
        let p = try #require(made), r = p.renderer
        (r.fades, r.context.isCalm) = (true, true)
        var rises: Set<Double> = []
        for _ in 0 ..< 200 where r.blend < 1 {
            await p.draw(p.camera(46.6, 7.9, 15, 50))
            if r.blend > 0, let f = r.frame { rises.insert(f.rise) }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(r.blend == 1 && rises == [WorldFrame.rise(pitch: 50)])
    }

    /// The renderer itself opens and closes it.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theWorldKeepsIt() async throws {
        let d = defaults(), made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(
            latitude: 46.6,
            longitude: 7.9
        ))) }
        let p = try #require(made)
        p.renderer.watch = WorldWatch(d)
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        #expect(WorldDiary.last(in: d)?.isOpen == true)
        for _ in 0 ..< 8 { await p.draw(p.camera(46.6, 7.9, 15, 0)) }
        #expect(WorldDiary.last(in: d)?.isOpen == false, "the map is flat")
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        p.renderer.sleep()
        #expect(WorldDiary.last(in: d)?.isOpen == false, "another page lies over it")
    }
}
