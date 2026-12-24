import CoreGraphics

/// Where the soft edges of the screen begin over the map and where they are full (docs/layout.md): behind what always stands there and never
/// beyond it. (On the pages it is the system's: by the height of what is in the bars.)
/// In points from that edge of the screen.
nonisolated enum EdgeReach {
    struct Span: Equatable, Sendable {
        /// Nothing of it further in than this, all of it from here on out.
        var end: CGFloat, full: CGFloat

        /// How much of it there is: soft at both ends, so that no line is seen.
        /// - Parameter distance: from the edge of the screen
        func share(at distance: CGFloat) -> CGFloat {
            guard end > full else { return distance < end ? 1 : 0 }
            return part((end - distance) / (end - full), from: 0, to: 1)
        }
    }

    /// What comes in only between two points of another curve, softly itself.
    static func part(_ share: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        let t = min(1, max(0, (share - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// How much of the page's colour is over the edge of the screen.
    static let colour: CGFloat = 0.86
    /// Over an aerial photo instead: the blur's radius (on the pages' colour it is as strong as the system's), and how much black is over it,
    /// just so much that white is read over the whitest snow.
    static let radius: CGFloat = 5, shade: CGFloat = 0.45
    /// How white the tabs are that are not chosen: the system's grey is too faint where the edge only begins, over snow.
    static let quiet: CGFloat = 0.72

    /// It ends beside the round buttons, which stand on their own glass, and is full behind the upper part of the clock.
    /// - Parameter safe: what the system keeps for the clock, less on an iPhone with a home button
    static func top(safe: CGFloat) -> Span { Span(end: safe + 28, full: safe * 0.42) }
    /// - Parameters:
    ///   - tabs: up to the top of the tabs
    ///   - strip: how high the strip over them is
    static func foot(tabs: CGFloat, gap: CGFloat, strip: CGFloat) -> Span { Span(end: tabs + gap + strip / 2, full: tabs * 0.7) }
}
