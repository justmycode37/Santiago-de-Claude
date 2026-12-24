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

    /// The blur's radius at the very edge, and how much of the page's colour is over it there.
    static let radius: CGFloat = 5, colour: CGFloat = 0.86
    /// Over an aerial photo instead: nothing there is brighter than this grey (snow, a roof in the sun), and all of it a little darker.
    /// White on it has more than 4.5:1, and a wood or a street stays nearly as it is.
    static let brightest: CGFloat = 0.42, shade: CGFloat = 0.1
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
