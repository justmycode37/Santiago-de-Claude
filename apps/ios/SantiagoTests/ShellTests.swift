// LOGIC_TEST
import CoreGraphics
import Foundation
import Testing
@testable import Santiago

private extension PagePaths {
    mutating func open(_ route: Route, needsMap: Bool, on page: AppPage) -> AppPage {
        dispatch(on: page, kind: { _ in needsMap ? .mapOnly : .other }) { .open(card: $0(route)) }.state.page
    }
    mutating func moveFromMap(to page: AppPage, _ goes: @escaping (Route) -> Bool) {
        dispatch(on: .map, kind: { goes($0) ? .other : .mapOnly }) { _ in .fromMap(target: page) }
    }
    mutating func moveToMap(from page: AppPage) {
        dispatch(on: page, kind: { _ in .other }) { _ in .toMap }
    }
}

struct PagePathsTests {
    init() throws {
        try RulesDoor.open()
    }

    @Test func whatNeedsTheMapGoesThere() {
        var p = PagePaths<String>()
        #expect(p.open("board", needsMap: false, on: .now) == .now)
        #expect(p.open("guide", needsMap: true, on: .now) == .map)
        #expect(p[.now] == ["board"])
        #expect(p[.map] == ["guide"])
        #expect(p[.explore].isEmpty)
        #expect(p.everywhere == ["board", "guide"])
    }

    @Test func nothingIsLaidOverItself() {
        var p = PagePaths<String>()
        _ = p.open("guide", needsMap: true, on: .now)
        #expect(p.open("guide", needsMap: true, on: .explore) == .map)
        #expect(p[.map] == ["guide"])
    }

    @Test func aTripMovesToTheMap() {
        var p = PagePaths<String>()
        p[.now] = ["journeys", "journey"]
        p[.map] = ["place"]
        p.moveToMap(from: .now)
        #expect(p[.map] == ["journeys", "journey"])
        #expect(p[.now].isEmpty)
        p.moveToMap(from: .explore)
        #expect(p[.map] == ["journeys", "journey"], "nothing to show leaves the map as it is")
        p.moveToMap(from: .map)
        #expect(p[.map] == ["journeys", "journey"])
    }

    @Test func aTripIsLeftOnceItIsNowhere() {
        var on = PagePaths<String>(), now = PagePaths<String>()
        on[.now] = ["journeys", "journey"]
        func isLeft() -> Bool {
            on.isLeft(in: now) { $0.hasPrefix("journey") }
        }
        now[.now] = ["journeys"]
        #expect(!isLeft())
        now[.now] = []
        #expect(isLeft())
        now[.explore] = ["journeys"]
        #expect(!isLeft(), "still open on another page")
        now = on
        now.moveToMap(from: .now)
        #expect(!isLeft(), "it goes on over the map")
        on = now
        now[.map] = []
        #expect(isLeft(), "from the map as from a page")
        on = PagePaths()
        #expect(!isLeft(), "there was none")
    }

    @Test func thereIsOneTripAtATime() {
        func isTrip(_ r: String) -> Bool {
            r.hasPrefix("journey")
        }
        var p = PagePaths<String>()
        p[.now] = ["place", "journeys", "journey"]
        var old = p
        p[.map] = ["journeys"]
        p.keepOne(since: old, isTrip)
        #expect(p[.map] == ["journeys"])
        #expect(p[.now] == ["place"], "it leaves the page it was on")
        old = p
        p[.explore] = ["place"]
        p.keepOne(since: old, isTrip)
        #expect(p[.map] == ["journeys"], "nothing else does that")
    }

    @Test func backFromTheMapToWhereItCameFrom() {
        var p = PagePaths<String>()
        p[.now] = ["journeys", "journey"]
        p.moveToMap(from: .now)
        p[.map].append("vehicle")
        p.moveFromMap(to: .now) { $0 != "vehicle" }
        #expect(p[.now] == ["journeys", "journey"])
        #expect(p[.map].isEmpty)
    }

    @Test func removedOnEveryPage() {
        var p = PagePaths<String>()
        p[.now] = ["a", "b"]
        p[.explore] = ["b"]
        p.removeAll { $0 == "b" }
        #expect(p[.now] == ["a"])
        #expect(p.everywhere == ["a"])
        var empty = PagePaths<String>()
        empty[.map] = []
        #expect(empty == PagePaths())
    }
}

struct MenuProgressTests {
    @Test func followsTheFinger() {
        let half = MenuProgress.width / 2
        #expect(MenuProgress.at(0, moved: half, isRightToLeft: false) == 0.5)
        #expect(MenuProgress.at(1, moved: -half, isRightToLeft: false) == 0.5)
        #expect(MenuProgress.at(0, moved: -half, isRightToLeft: true) == 0.5)
        #expect(MenuProgress.at(0, moved: 2000, isRightToLeft: false) == 1)
        #expect(MenuProgress.at(0, moved: -20, isRightToLeft: false) == 0)
    }

    @Test func aFlickIsEnough() {
        #expect(MenuProgress.opens(0.6, speed: 0, isRightToLeft: false))
        #expect(!MenuProgress.opens(0.4, speed: 0, isRightToLeft: false))
        #expect(MenuProgress.opens(0.15, speed: 900, isRightToLeft: false))
        #expect(!MenuProgress.opens(0.9, speed: -900, isRightToLeft: false))
        #expect(MenuProgress.opens(0.15, speed: -900, isRightToLeft: true))
    }

    @Test func scrollingIsLeftAlone() {
        #expect(MenuProgress.begins(CGPoint(x: 300, y: 40), isOpen: false, isRightToLeft: false))
        #expect(!MenuProgress.begins(CGPoint(x: 300, y: 280), isOpen: false, isRightToLeft: false))
        #expect(!MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: false, isRightToLeft: false))
        #expect(MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: true, isRightToLeft: false))
        #expect(MenuProgress.begins(CGPoint(x: -300, y: 0), isOpen: false, isRightToLeft: true))
    }
}

struct EdgeReachTests {
    @Test func staysBehindWhatStandsThere() {
        let foot = EdgeReach.foot(tabs: 80, gap: 10, strip: 54)
        for safe in [20, 47, 59, 62] as [CGFloat] {
            let top = EdgeReach.top(safe: safe)
            #expect(top.end < safe + 6 + 48) // sharp beside the round buttons, which end there
            #expect(top.end > safe && top.full < safe) // full only behind the clock
        }
        #expect(foot.end == 117) // from the strip's middle
        #expect(foot.full < 80)
    }

    /// Under a page's photos no word is read between the strip and the tabs, nor behind these, and none is soft above the strip.
    @Test func isFullBelowTheStrip() {
        for strip in [44, 54, 96] as [CGFloat] {
            let page = EdgeReach.page(tabs: 80, gap: 10, strip: strip)
            #expect(page.end == 90 + strip) // the strip's upper edge
            for y in stride(from: 0, through: 90, by: 10) as StrideThrough<CGFloat> { #expect(page.share(at: y) == 1) }
        }
        let bare = EdgeReach.page(tabs: 80, gap: 10, strip: nil)
        #expect(bare.full >= 40 && bare.full < 80 && bare
            .end <= 110) // (behind the symbols, and the row above is sharp)
        for bar in [66, 102,
                    156] as [CGFloat]
        { // (behind the page's buttons, and full below the upper ones; with the strip under them it is full there too)
            let own = EdgeReach.page(tabs: 80, gap: 10, strip: nil, bar: bar), both = EdgeReach.page(
                tabs: 80,
                gap: 10,
                strip: 54,
                bar: bar
            )
            #expect(own.end == 90 + bar && own.full >= 90 && own.end - own.full <= 66)
            #expect(both.end == own.end + 64 && both.full >= 90 + 54)
        }
        #expect(EdgeReach.overPhotos < 0.6) // (a blur, no fade to white or black)
    }

    /// While the search is open no row is read between its field and the keyboard, nor under the keyboard's round corners, and none is soft over the field.
    @Test func isFullBehindTheButtonsOfASheet() {
        for safe in [0, 34] as [CGFloat] {
            let one = EdgeReach.sheet(bar: 66, safe: safe), stacked = EdgeReach.sheet(bar: 130, safe: safe)
            #expect(one.end == safe + 66 && stacked.end == safe + 130) // not beyond the buttons
            #expect(one.share(at: safe) == 1 && stacked.share(at: safe + 60) == 1)
        }
    }

    @Test func isFullBelowTheField() {
        for strip in [54, 72, 96] as [CGFloat] {
            let field = EdgeReach.field(gap: 10, strip: strip)
            #expect(field.end == EdgeReach.under + 10 + strip) // the field's upper edge
            for y in stride(from: 0, through: EdgeReach.under + 10, by: 5) { #expect(field.share(at: y) == 1) }
        }
        #expect(EdgeReach.under >= 34) // (without a keyboard: down to the edge of the screen)
    }

    @Test func comesInSoftly() {
        let s = EdgeReach.Span(end: 118, full: 30)
        #expect(s.share(at: 118) == 0 && s.share(at: 30) == 1 && s.share(at: 0) == 1)
        #expect(s.share(at: 110) < 0.03)
        #expect(EdgeReach.Span(end: 0, full: 0).share(at: 0) == 0)
    }

    /// The grain breaks up the lines between two shades, and is itself about one of what is seen.
    @Test func hasNoBands() {
        var random = SystemRandomNumberGenerator()
        let span = EdgeReach.top(safe: 62), height = 270, width = 256
        let grain = EdgeReach.grain(span, most: EdgeReach.colour, width: width, height: height, using: &random)
        #expect(grain.count == width * height)
        for y in 0 ..< height {
            let row = grain[y * width ..< (y + 1) * width],
                share = span.share(at: span.end * (CGFloat(y) + 0.5) / CGFloat(height))
            #expect(CGFloat(row.max()!) * (1 - share * EdgeReach.colour) < 2)
            #expect(row.reduce(0) { $0 + Double($1) } / Double(width) * (1 - share * EdgeReach.colour) < 0.75)
            if share > 0.2 { #expect(Set(row).count > 1) }
        }
        #expect(grain.suffix(width * 6).count { $0 > 0 } < width * 6 / 20) // (no line where it begins)
    }

    /// It is made on the main thread: with a random number for each pixel it took 17 ms on a Mac in a release build, two frames of an iPhone's.
    @Test func grainTakesFewRandomNumbers() {
        struct Counting: RandomNumberGenerator {
            var random = SystemRandomNumberGenerator(), count = 0
            mutating func next() -> UInt64 {
                count += 1; return random.next()
            }
        }
        var counting = Counting()
        _ = EdgeReach.grain(EdgeReach.top(safe: 62), most: EdgeReach.colour, width: 256, height: 270, using: &counting)
        #expect(counting.count > 0 && counting.count <= 256 * 270 / 8)
    }

    /// While the strip grows from its least to its largest height: a handful of pictures, and still about one shade of what is seen.
    @Test func grainIsMadeForAFewHeightsOnly() {
        let spans = stride(from: CGFloat(0), through: 120, by: 0.5).map { EdgeReach.foot(tabs: 80, gap: 10, strip: $0) }
        #expect(Set(spans.map(\.inSteps)).count < 10)
        for s in spans {
            let made = s.inSteps
            #expect(made.end >= s.end && made.end < s.end + 8 && made.full == s.full)
            for y in stride(from: CGFloat(0), to: s.end, by: 2) {
                #expect((1 - s.share(at: y) * EdgeReach.colour) / (1 - made.share(at: y) * EdgeReach.colour) < 1.3)
            }
            #expect(made.share(at: s.end) < 0.08) // (no line where it is cut off)
        }
    }

    /// Over the brightest there can be, snow, white and the tabs that are not chosen stay readable, these also where the edge is not yet all there.
    @Test func whiteIsReadOverAnyPhoto() {
        func light(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func contrast(_ white: Double, _ share: Double) -> Double {
            let blurred = 1 - 0.2 * share // (what the system's dark blur leaves of white at this radius)
            let ground = blurred * (1 - EdgeReach.shade * share)
            return (light(white + ground * (1 - white)) + 0.05) / (light(ground) + 0.05)
        }
        #expect(contrast(1, EdgeReach.top(safe: 62).share(at: 34)) >= 4.5) // the clock
        let iconTop: CGFloat = 64 // from the foot of the screen
        #expect(contrast(EdgeReach.quiet, EdgeReach.foot(tabs: 80, gap: 10, strip: 54).share(at: iconTop)) >= 3)
    }
}

struct MenuVeilTests {
    /// The menu's lines: a long one among short ones, from the side it comes from.
    private let words = [
        CGRect(x: 26, y: 114, width: 90, height: 24),
        CGRect(x: 26, y: 164, width: 110, height: 24),
        CGRect(x: 26, y: 310, width: 150, height: 20),
        CGRect(x: 26, y: 530, width: 110, height: 20)
    ]
    private func reaches(_ words: [CGRect]) -> [CGFloat] {
        MenuVeil
            .reaches(from: 0, rows: 146, width: 402, words: words)
    }
    private func share(_ x: CGFloat, _ y: CGFloat, _ words: [CGRect]) -> CGFloat {
        MenuVeil.share(
            at: x,
            reach: reaches(words)[Int(y / MenuVeil.step)]
        )
    }

    @Test func isThereFromTheTopToTheFoot() {
        for y in stride(from: CGFloat(0), to: 874, by: 40) { #expect(share(0, y, words) > 0.9) }
        #expect(share(100, 870, words) < share(100, 320, words) - 0.1) // much less far where nothing is written
    }

    @Test func everyWordIsCovered() {
        let long = words + [CGRect(x: 26, y: 400, width: 300, height: 20)] // (one alone reaches far: another language)
        for all in [words, long] { for w in all { #expect(share(w.maxX, w.midY, all) > 0.68) } }
    }

    @Test func isOneCalmShape() {
        let r = reaches(words)
        #expect(zip(r, r.dropFirst()).allSatisfy { abs($0 - $1) < 4 }) // no line of the menu is to be seen in it
        let row = stride(from: CGFloat(0), through: 402, by: 6).map { MenuVeil.share(at: $0, reach: 150) }
        #expect(zip(row, row.dropFirst()).allSatisfy { $0 >= $1 && $0 - $1 < 0.05 }) // a long fade
        #expect(row[0] == 1 && row.last! == 0)
    }

    @Test func turnsRoundWithTheLanguage() {
        let area = CGRect(x: 0, y: 0, width: 402, height: 874), a = MenuVeil.masks(
            in: area,
            words: words,
            isMirrored: false
        ), b = MenuVeil.masks(in: area, words: words, isMirrored: true)
        #expect(a.width == 67 && a.height == 146 && a.bytes.count == MenuVeil.steps.count && a.bytes
            .allSatisfy { $0.count == 67 * 146 })
        #expect(Array(a.bytes[0][0 ..< 67]) == b.bytes[0][0 ..< 67].reversed())
        #expect(zip(a.bytes[0], a.bytes[1]).allSatisfy { $0 >= $1 }) // the softer one reaches farther
    }

    @Test func thePageIsSoftBeforeTheWordsAreThere() {
        let away = MenuVeil.parts(0), all = MenuVeil.parts(1), half = MenuVeil.parts(0.5)
        #expect(away.soft == 0 && away.deep == 0)
        #expect(all.soft == 1 && all.deep == 1)
        #expect(half.soft == 1 && half.deep > 0.2 && half.deep < 0.6)
    }
}

struct CoverTurnTests {
    @Test func thePageShowsItUnlessTheSheetIsUp() {
        var t = CoverTurn()
        t.next(wanted: false, isSheetUp: false)
        #expect(t.host == nil)
        t.next(wanted: true, isSheetUp: false)
        #expect(t.host == .page)
        t = CoverTurn()
        t.isSheetThere = true
        t.next(wanted: true, isSheetUp: true)
        #expect(t.host == .sheet)
    }

    @Test func waitsForASheetThatIsStillGoing() {
        var t = CoverTurn()
        t.isSheetThere = true
        t.next(wanted: true, isSheetUp: false)
        #expect(t.host == nil)
        t.sheetGone()
        t.next(wanted: true, isSheetUp: false)
        #expect(t.host == .page)
    }

    @Test func theNextOneIsAskedForAnew() {
        // the piste map, asked for while the map's layers go: between the two nobody has the place
        var t = CoverTurn()
        t.next(wanted: true, isSheetUp: false)
        t.next(wanted: true, isSheetUp: false)
        #expect(t.host == .page)
        t.gone()
        #expect(t.host == nil)
        t.next(wanted: true, isSheetUp: false)
        #expect(t.host == .page)
    }

    @Test func theSheetTakesItsCoverAlong() {
        var t = CoverTurn()
        t.isSheetThere = true
        t.next(wanted: true, isSheetUp: true)
        t.sheetGone()
        #expect(t.host == nil && !t.isSheetThere)
    }
}
