import SwiftUI

/// The three tabs: symbols that stand free, the chosen one filled on a soft pill, with no bar around them (docs/layout.md). A tap lets the
/// pill slide over, its front edge ahead of the other. Under a finger that slides it turns into a lens of clear glass.
struct PageTabs: View {
    /// The page on show.
    let page: AppPage
    /// They stand over a photo (`OnPhoto`).
    var isOnPhoto = false
    /// One is chosen, or the one on show once more.
    let choose: (AppPage) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorScheme) private var scheme
    /// The pill's two ends, from the left of the tabs.
    @State private var ends: (left: CGFloat, right: CGFloat)?
    /// The tab under the finger that slides, and how fast it goes.
    @State private var over: AppPage?
    @State private var speed: CGFloat = 0
    /// Goes back by itself, also where the system takes the touch away and `onEnded` never comes.
    @GestureState private var isSliding = false

    private static let slot = CGSize(width: 74, height: 46), gap: CGFloat = 22
    private static let width = slot.width * 3 + gap * 2

    private var chosen: AppPage { over ?? page }
    private var isHeld: Bool { over != nil }

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach(AppPage.allCases) { p in
                Button { if page != p { Haptics.play(.select) }; choose(p) } label: { symbol(p) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(p.title)
                    .accessibilityAddTraits(page == p ? .isSelected : [])
                    .accessibilityShowsLargeContentViewer { Label(p.title, symbol: p.symbol) }
            }
        }
        .frame(width: Self.width, height: ShellSize.bar)
        .background(alignment: .leading) { pill }
        .overlay(alignment: .leading) { lens }
        .contentShape(Rectangle().inset(by: -8))
        .highPriorityGesture(slide)
        .haptic(.select, trigger: over, always: true) { was, now in now != nil && now != (was ?? page) }
        .onChange(of: isSliding) { _, on in if !on, isHeld { letGo(on: page) } }
        .onChange(of: page) { _, to in if !isHeld { settle(on: to) } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func symbol(_ p: AppPage) -> some View {
        let isOn = chosen == p
        return Image(symbol: isOn ? p.filledSymbol : p.symbol)
            .font(.system(size: 21, weight: .medium))
            .contentTransition(still ? .identity : .symbolEffect(.replace.offUp.wholeSymbol, options: .speed(2)))
            .foregroundStyle(isOn ? AnyShapeStyle(.primary) : isOnPhoto && scheme == .dark ?
                AnyShapeStyle(.primary.opacity(EdgeReach.quiet)) : AnyShapeStyle(.secondary))
            .scaleEffect(isHeld && isOn && !still ? 1.18 : 1) // (what is under the lens is larger)
            .animation(.snappy(duration: 0.2), value: isHeld)
            .animation(.snappy(duration: 0.2), value: isOn)
            .frame(width: Self.slot.width, height: ShellSize.bar)
            .contentShape(Rectangle())
    }

    // MARK: The pill (drawn from the left whatever the language: the finger is measured so)

    private var shown: (left: CGFloat, right: CGFloat) { ends ?? slot(page) }

    private var pill: some View {
        Capsule().fill(Palette.chosen)
            .frame(width: shown.right - shown.left, height: Self.slot.height)
            .offset(x: shown.left)
            .opacity(isHeld ? 0 : 1)
            .environment(\.layoutDirection, .leftToRight)
            .frame(width: Self.width, alignment: direction == .rightToLeft ? .trailing : .leading)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var lens: some View {
        if isHeld {
            Color.clear
                .frame(width: shown.right - shown.left, height: ShellSize.bar + 2 - min(speed / 250, 6))
                .glassEffect(.clear, in: .capsule)
                .offset(x: shown.left)
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: Self.width, alignment: direction == .rightToLeft ? .trailing : .leading)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func slot(_ p: AppPage) -> (left: CGFloat, right: CGFloat) {
        let i = AppPage.allCases.firstIndex(of: p) ?? 0,
            n = direction == .rightToLeft ? AppPage.allCases.count - 1 - i : i
        let left = CGFloat(n) * (Self.slot.width + Self.gap)
        return (left, left + Self.slot.width)
    }

    /// The end that leads goes first and the other follows: the pill stretches on its way.
    private func settle(on p: AppPage) {
        let now = shown, to = slot(p)
        ends = now
        guard !still else { return ends = to }
        let first = Animation.snappy(duration: 0.24), then = Animation.snappy(duration: 0.42, extraBounce: 0.05)
        withAnimation(to.left > now.left ? then : first) { ends?.left = to.left }
        withAnimation(to.left > now.left ? first : then) { ends?.right = to.right }
    }

    private var slide: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isSliding) { _, on, _ in on = true }
            .onChanged { d in
                if !isHeld { Haptics.prepare(.select) }
                let x = min(max(d.location.x, Self.slot.width / 2), Self.width - Self.slot.width / 2)
                let half = 43 + (still ? 0 : min(abs(d.velocity.width) / 60, 14))
                withAnimation(still ? nil : .interactiveSpring(duration: isHeld ? 0.14 : 0.25)) {
                    ends = (x - half, x + half)
                    speed = abs(d.velocity.width)
                    over = AppPage.allCases.min { abs(middle($0) - x) < abs(middle($1) - x) }
                }
            }
            .onEnded { _ in
                let to = over ?? page
                if to != page { choose(to) }
                letGo(on: to)
            }
    }

    private func letGo(on p: AppPage) {
        withAnimation(still ? nil : .snappy(duration: 0.3)) { over = nil; speed = 0 }
        settle(on: p)
    }

    private func middle(_ p: AppPage) -> CGFloat {
        slot(p).left + Self.slot.width / 2
    }
}

extension AppPage {
    var title: LocalizedStringKey {
        switch self {
        case .now: "Now"
        case .map: "Map"
        case .explore: "Explore"
        }
    }

    var symbol: String {
        switch self {
        case .now: AppSymbol.house
        case .map: "map"
        case .explore: "signpost.right.and.left"
        }
    }

    var filledSymbol: String { symbol + ".fill" }
}
