// LOGIC_TEST
import Foundation
import QuartzCore
import Testing
@testable import Santiago

/// What the map in 3D did on this iPhone, and when it goes flat by itself.
struct MapDiaryTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "map-diary-\(UUID())")!
    }
    /// A frame of the engine, in 3D.
    private func frame(_ w: MapWatch, _ now: Double, moving: Bool = false, whole: Bool = true) {
        w.frame(now, isMoving: moving, is3D: true, isWhole: whole, due: 1 / 60)
    }

    /// The app goes while 3D is on the screen: the next start knows it, once.
    @MainActor @Test func aFallIsKnownAtTheNextStartOnce() {
        let d = defaults(), watch = MapWatch(d)
        #expect(MapDiary.start(in: d) == .asChosen, "there was no 3D yet")
        frame(watch, 10, whole: false)
        #expect(MapDiary.last(in: d)?.isOpen == true, "from the first frame on")
        #expect(MapDiary.start(in: d) == .flatOnce)
        #expect(MapDiary.start(in: d) == .asChosen)
        #expect(MapDiary.last(in: d)?.line.contains("ended unexpectedly") == true)
    }

    /// One fall may be an empty battery: only the second in a row switches the setting off, and a good time in 3D between them counts.
    @MainActor @Test func onlyTheSecondFallInARowSwitches3DOff() {
        let d = defaults()
        func use(_ seconds: Double, falls: Bool) -> MapDiary.Start {
            let watch = MapWatch(d), now = CACurrentMediaTime()
            frame(watch, now - seconds)
            if !falls { watch.close() }
            return MapDiary.start(in: d)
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
        let d = defaults(), watch = MapWatch(d)
        frame(watch, 10)
        watch.close()
        #expect(MapDiary.start(in: d) == .asChosen)
        #expect(MapDiary.last(in: d)?.line.contains("ended") == false)
        watch.isAway = true
        frame(watch, 15)
        #expect(MapDiary.start(in: d) == .asChosen, "swiped away in the app switcher, where the map goes on moving")
        watch.isAway = false
        // …and back in it, it may fall again
        frame(watch, 20)
        #expect(MapDiary.start(in: d) == .flatOnce)
    }

    /// An update ends the app, too.
    @MainActor @Test func anUpdateIsNoFall() {
        let d = defaults(), watch = MapWatch(d)
        frame(watch, 10)
        #expect(MapDiary.start(in: d, build: "9.9 (999)") == .asChosen)
        #expect(MapDiary.start(in: d) == .asChosen, "nor later")
    }

    /// The first picture is timed from the first frame in 3D; what was left before is not counted.
    @MainActor @Test func theFirstPictureIsTimed() {
        let watch = MapWatch(defaults()), other = MapWatch(defaults())
        frame(watch, 100, whole: false)
        frame(watch, 103)
        frame(watch, 105)
        #expect(watch.diary.loaded == 3)
        frame(other, 100, whole: false)
        other.close()
        frame(other, 110)
        #expect(other.diary.loaded == 0, "from when it was opened again")
    }

    /// The pauses of a map at rest are no late frames, and a flat map is not 3D.
    @MainActor @Test func theNumbersAreThePhones() {
        let d = defaults(), watch = MapWatch(d)
        var t = 10.0
        frame(watch, t, moving: true)
        for i in 0 ..< 100 { t += i % 10 == 0 ? 0.05 : 1 / 60; frame(watch, t, moving: true) }
        frame(watch, t + 0.5)
        frame(watch, t + 1, moving: true)
        watch.warned()
        watch.frame(t + 2, isMoving: true, is3D: false, isWhole: true, due: 1 / 60)
        let n = watch.diary
        #expect(n.frames == 100 && n.late == 10 && abs(n.longest - 0.05) < 1e-9 && n.warnings == 1 && !n.isOpen)
        #expect(n.memory > 1_000_000 && MapDiary.last(in: d) == n)
        #expect(n.line.contains("10.0 % of 100 frames late · longest 50 ms"))
    }

    /// It says so when the phone cannot keep up.
    @MainActor @Test func aSlowPhoneIsHeardOf() {
        let watch = MapWatch(defaults())
        var n = 0
        watch.tooMuch = { n += 1 }
        for i in 0 ..< 300 { frame(watch, Double(i) * 0.04, moving: true) }
        #expect(n == 1)
    }

    /// It is written down ever more seldom, and at once when something happens: the mark is there from the first frame on, and after a fall little is missing.
    @MainActor @Test func itIsWrittenSeldomAndInTime() {
        let d = defaults(), watch = MapWatch(d), from = CACurrentMediaTime() - 1000
        var written: [Double] = []
        for i in 0 ... 300 {
            let t = Double(i)
            frame(watch, from + t, whole: false)
            let seen = MapDiary.last(in: d)?.seen ?? -1
            if seen != written.last { written.append(seen) }
            #expect(t - seen <= max(8, min(t / 2 + 4, DiaryPace.most + 4)), "after \(t) s")
        }
        #expect(written.first == 0 && written.count < 30, "\(written)") // (9, and one more whenever the memory grows)
        #expect(MapDiary.last(in: d)?.isOpen == true)
        watch.warned()
        #expect(MapDiary.last(in: d) == watch.diary && watch.diary.seen > 900)
        watch.close()
        #expect(MapDiary.last(in: d) == watch.diary && !watch.diary.isOpen)
        let was = watch.diary
        watch.warned()
        #expect(watch.diary == was, "3D is not on the screen")
    }

    /// Much more memory than was written down is written at once.
    @Test func muchMemoryIsWrittenAtOnce() {
        var p = DiaryPace()
        func due(_ t: Double, _ mb: UInt64) -> Bool {
            p.isDue(t, memory: mb << 20)
        }
        p.begin()
        p.wrote(0, memory: 100 << 20)
        #expect(!due(2, 163))
        #expect(due(2, 164))
        p.wrote(2, memory: 164 << 20)
        #expect(!due(4, 170) && due(5, 170))
        p.wrote(5, memory: 170 << 20)
        #expect(!due(10, 170) && due(11, 170))
        // opened again it begins anew
        p.begin()
        p.wrote(20, memory: 170 << 20)
        #expect(due(23, 170))
    }

    /// Late for long: only then.
    @Test func thePhoneIsGivenTime() {
        func run(_ seconds: Double, late: Int) -> Bool {
            var p = MapPatience(), isEnough = false, t = 0.0, i = 0
            while t < seconds {
                let interval = i % 10 < late ? 0.04 : 1 / 60
                isEnough = p.frame(interval: interval, due: 1 / 60) || isEnough
                t += interval
                i += 1
            }
            return isEnough
        }
        #expect(!run(9, late: 10))
        #expect(run(11, late: 4))
        #expect(!run(60, late: 2), "one in five late is seen, but is no reason")
    }
}
