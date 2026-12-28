import CoreGraphics

/// Where the soft edges of the screen begin over the map and where they are full (docs/layout.md): behind what always stands there and never
/// beyond it. (On the pages it is the system's: by the height of what is in the bars.)
/// In points from that edge of the screen.
nonisolated enum EdgeReach {
    struct Span: Hashable, Sendable {
        /// Nothing of it further in than this, all of it from here on out.
        var end: CGFloat, full: CGFloat

        /// How much of it there is: soft at both ends, so that no line is seen.
        /// - Parameter distance: from the edge of the screen
        func share(at distance: CGFloat) -> CGFloat {
            guard end > full else { return distance < end ? 1 : 0 }
            return part((end - distance) / (end - full), from: 0, to: 1)
        }

        /// The span its grain is made for, up to 8 pt further in: while the strip grows or goes not every height on the way needs a picture of its own.
        var inSteps: Span { Span(end: (end / 8).rounded(.up) * 8, full: full) }
    }

    /// What comes in only between two points of another curve, softly itself.
    static func part(_ share: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        let t = min(1, max(0, (share - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// A little grain under the colour, in 255ths, row after row from the edge of the screen inwards. Between the map and the page there are only
    /// a few shades: over all the width each would end at the same line, and the soft edge would be seen as bands. With it every line is broken
    /// up into single pixels. It is about one shade of what is seen in the end, whatever the colour over it hides, and comes in with it.
    /// - Parameter most: how much of the colour there is at the edge of the screen
    static func grain(
        _ span: Span,
        most: CGFloat,
        width: Int,
        height: Int,
        using random: inout some RandomNumberGenerator
    ) -> [UInt8] {
        // (made on the main thread the first time a height is seen: eight pixels of each random number and only whole ones, or it takes longer than a frame)
        [UInt8](unsafeUninitializedCapacity: width * height) { grain, count in
            for y in 0 ..< height {
                let share = span.share(at: span.end * (CGFloat(y) + 0.5) / CGFloat(height))
                let shades = min(8, 1 / max(0.01, 1 - share * most)) * min(1, share * 6),
                    upTo = UInt32((shades + 1) * 256)
                var eight: UInt64 = 0
                for x in 0 ..< width {
                    if x % 8 == 0 { eight = random.next() }
                    grain.initializeElement(
                        at: y * width + x,
                        to: UInt8(truncatingIfNeeded: (UInt32(eight & 255) * upTo) >> 16)
                    )
                    eight >>= 8
                }
            }
            count = width * height
        }
    }

    /// How much of the page's colour is over the edge of the screen.
    static let colour: CGFloat = 0.86
    /// And over the photos of a page: they keep their own colours, and the tabs are still read on them.
    static let overPhotos: CGFloat = 0.45
    /// And in the sheet over the map, which is glass at half height: more would be a patch on it.
    static let overGlass: CGFloat = 0.45
    /// Over an aerial photo instead: the blur's radius (on the pages' colour it is as strong as the system's), and how much black is over it,
    /// just so much that white is read over the whitest snow.
    static let radius: CGFloat = 5, shade: CGFloat = 0.45
    /// How white the tabs are that are not chosen: the system's grey is too faint where the edge only begins, over snow.
    static let quiet: CGFloat = 0.72

    /// It ends beside the round buttons, which stand on their own glass, and is full behind the upper part of the clock.
    /// - Parameter safe: what the system keeps for the clock, less on an iPhone with a home button
    static func top(safe: CGFloat) -> Span {
        Span(end: safe + 28, full: safe * 0.42)
    }
    /// Under what scrolls: it comes in behind the strip, whose glass hides where, and is full from the strip's lower edge on. Without a strip it needs
    /// some room to come in softly, and is full where the tabs' symbols begin.
    /// The page's own buttons over them are as the strip: it comes in behind the upper ones, and is full below.
    /// - Parameters:
    ///   - strip: how high the strip over the tabs is, nil where there is none
    ///   - bar: how high the page's own bar with buttons over these is, 0 where there is none
    static func page(tabs: CGFloat, gap: CGFloat, strip: CGFloat?, bar: CGFloat = 0) -> Span {
        if bar > 0, case let under = tabs + gap + (strip.map { $0 + gap } ?? 0) { return Span(
            end: under + bar,
            full: under + max(0, bar - 64)
        ) }
        return strip.map { Span(end: tabs + gap + $0, full: tabs + gap) } ?? Span(end: tabs + 22, full: tabs - 22)
    }
    /// In the sheet over the map, behind its bar with buttons.
    /// - Parameter safe: what the system keeps for the home indicator
    static func sheet(bar: CGFloat, safe: CGFloat) -> Span {
        Span(end: safe + bar, full: safe + max(0, bar - 64))
    }
    /// Under the rows of the search: it comes in behind the field, and is full from there down.
    static func field(gap: CGFloat, strip: CGFloat) -> Span {
        Span(end: under + gap + strip, full: under + gap)
    }
    /// So far it goes on under the keyboard, whose corners are round, and without one to the edge of the screen.
    static let under: CGFloat = 40
    /// - Parameters:
    ///   - tabs: up to the top of the tabs
    ///   - strip: how high the strip over them is
    static func foot(tabs: CGFloat, gap: CGFloat, strip: CGFloat) -> Span {
        Span(
            end: tabs + gap + strip / 2,
            full: tabs * 0.7
        )
    }
}
