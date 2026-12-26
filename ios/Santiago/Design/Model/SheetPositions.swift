import CoreGraphics

/// How far a sheet is pulled up.
nonisolated enum SheetDetent: Hashable, Sendable, CaseIterable { case low, mid, full }

/// The web's sheets: each rests at heights of its own.
nonisolated enum SheetKind: Hashable, Sendable {
    /// src/app/home.ts
    case home
    /// src/app/sheet.ts: journeys, one of them, a trip under way. With one of them open (`isOne`) it goes up over the search bar.
    case journey(isOne: Bool)
    /// src/app/place-sheet.ts: a place, a list, a vehicle.
    case place
    /// src/extensions/ski/day-sheet.ts
    case skiDay
    /// src/extensions/hiking/index.ts: as high as what it shows, up to 60 % of the screen.
    case hikes

    var corner: CGFloat {
        switch self {
        case .home: 26
        case .journey: 28
        case .place, .skiDay, .hikes: 22
        }
    }
    /// The strip with the grip at its upper edge.
    var grip: CGFloat { self == .home ? 30 : 26 }
}

/// What the heights of a sheet depend on, in points from the top of the screen.
nonisolated struct SheetSpace: Hashable, Sendable {
    var screen = CGSize.zero
    var safeTop: CGFloat = 0, safeBottom: CGFloat = 0
    /// Where what lies at the top of the screen ends (the search bar, the trip's card, the bar under way): the web's `topUiBottom()`.
    var topBar: CGFloat = 0
    /// Where the trip's card begins: a single journey goes up to there.
    var topBarStart: CGFloat = 0
    /// Where the menu's button ends; 0 while the bottom bar has it.
    var menu: CGFloat = 0
    /// What the bottom bar takes (`--bar-space`); 0 without it.
    var bar: CGFloat = 0
    /// How tall the sheet's head is, without the grip, and what is pinned to its foot.
    var head: CGFloat = 60, foot: CGFloat = 0
    /// How tall what scrolls in it is, where the sheet goes by that (`sheetFits()`).
    var content: CGFloat = 0
}

/// Where the upper edge of a sheet rests, from the top of the screen, and how it follows a finger (`bindSheet`, `snapTo`).
nonisolated struct SheetPositions: Hashable, Sendable {
    var full: CGFloat, mid: CGFloat, low: CGFloat
    /// Pulled above this it covers the round buttons (`sheet-high`).
    var hides: CGFloat

    subscript(_ d: SheetDetent) -> CGFloat {
        switch d {
        case .low: low
        case .mid: mid
        case .full: full
        }
    }

    init(full: CGFloat, mid: CGFloat, low: CGFloat, hides: CGFloat) { (self.full, self.mid, self.low, self.hides) = (full, mid, low, hides) }

    init(_ kind: SheetKind, in s: SheetSpace) {
        let height = s.screen.height
        switch kind {
        case .home:
            // (travel.css: the sheet is as high as the screen below 64 points under the clock)
            let top = s.safeTop + 64, end = s.bar > 0 ? height - s.bar - s.safeBottom : height, low = max(top, end - kind.grip - 68 - (s.bar > 0 ? 10 : s.safeBottom))
            self.init(full: top, mid: min(low, max(top, end - max(310, min(height * 0.56, 540)))), low: low, hides: 150)
        case .journey(let isOne):
            // (under way nothing may be at the top but the clock)
            let below = (max(s.topBar, s.menu, s.safeTop) + 8).rounded(), isOver = (height < 520 || isOne) && s.topBar > 0
            let low = max(isOver ? below : below + 40, height - kind.grip - s.head - s.foot)
            let mid = min(low, max(below + 155, (height * 0.45).rounded()))
            self.init(full: isOver ? s.topBarStart : below, mid: low - mid < 60 ? low : mid, low: low, hides: max(176, s.topBar + 56))
        case .place:
            let full = max(260, height - s.topBar - 10), peek = min(full, 168 + s.bar)
            self.init(full: height - full, mid: height - max(peek, min(full, (height * 0.46).rounded())), low: height - peek, hides: max(176, s.topBar + 56))
        case .skiDay:
            let full = max(260, height - s.topBar - 10), peek = min(full, 168 + s.bar)
            self.init(full: height - full, mid: max(height - full, min(height - peek, (height * 0.4).rounded())), low: height - peek, hides: max(176, s.topBar + 56))
        case .hikes:
            let full = max(260, height - s.topBar - 10), all = min(full, height * 0.6, s.content > 0 ? kind.grip + s.head + s.content + s.bar + s.safeBottom : .infinity)
            self.init(full: height - full, mid: height - all, low: height - min(all, 168 + s.bar), hides: max(176, s.topBar + 56))
        }
    }

    /// The nearest one that is there: without a middle of its own the sheet has two heights.
    func there(_ d: SheetDetent) -> SheetDetent { d == .mid && mid >= low ? .low : d == .mid && mid <= full ? .full : d }

    /// Where a tap on the grip takes it.
    func tapped(_ kind: SheetKind, at d: SheetDetent) -> SheetDetent {
        switch (kind, d) {
        case (.hikes, _): d == .full ? there(.mid) : .full
        case (_, .full): .low
        case (.journey, .low): mid < low ? .mid : .full
        case (_, .low): there(.mid)
        case (_, .mid): .full
        }
    }

    /// The sheet under a finger: beyond its ends it gives way a little.
    func held(_ y: CGFloat) -> CGFloat {
        y < full ? full - min(16, (full - y).squareRoot()) : y > low ? low + min(32, (y - low) * 0.25) : y
    }

    /// Where it goes when the finger lets go.
    /// - Parameter speed: in points per millisecond, downwards
    func rest(at y: CGFloat, speed: CGFloat, from current: SheetDetent) -> SheetDetent {
        let order: [SheetDetent] = mid > full && mid < low ? [.full, .mid, .low] : [.full, .low]
        let nearest = order.dropFirst().reduce(order[0]) { abs(self[$1] - y) < abs(self[$0] - y) ? $1 : $0 }
        guard abs(speed) > 0.5, nearest == current, let i = order.firstIndex(of: current) else { return nearest }
        let next = i + (speed > 0 ? 1 : -1)
        return order.indices.contains(next) ? order[next] : nearest
    }
}

/// A finger on a sheet: whether it is the sheet's, and how fast it was at the end (the samples of the last 110 ms).
nonisolated struct SheetDrag: Sendable {
    /// How far a finger goes before it is one that pulls.
    static let threshold: CGFloat = 8
    private var samples: [(time: Double, y: CGFloat)]

    init(time: Double, y: CGFloat) { samples = [(time, y)] }

    enum Turn { case wait, mine, notMine }
    /// - Parameter inList: the finger is on what scrolls in the sheet, `scrolled` that far down
    static func turn(dx: CGFloat, dy: CGFloat, at d: SheetDetent, inList: Bool, scrolled: CGFloat) -> Turn {
        if max(abs(dx), abs(dy)) < threshold { return .wait }
        return abs(dx) > abs(dy) || (d == .full && inList && (scrolled > 0 || dy < 0)) ? .notMine : .mine
    }

    mutating func moved(time: Double, y: CGFloat) {
        samples.append((time, y))
        while samples.count > 2, time - samples[0].time > 0.11 { samples.removeFirst() }
    }

    /// In points per millisecond; none when the finger rested before it was lifted.
    func speed(at time: Double) -> CGFloat {
        guard let a = samples.first, let b = samples.last, b.time > a.time, time - b.time < 0.1 else { return 0 }
        return (b.y - a.y) / ((b.time - a.time) * 1000)
    }
}
