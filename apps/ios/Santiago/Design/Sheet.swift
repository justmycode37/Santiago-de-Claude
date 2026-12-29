import SwiftUI

/// The heights the sheet rests at: only the search field, about half the screen, all of it, and up to the trip's card.
extension PresentationDetent {
    static let peek = PresentationDetent.height(76)
    static let halfShare = 0.52, half = PresentationDetent.fraction(halfShare)
    /// Under way: what to do now (so high) with the buttons under it.
    /// - Parameter screen: how high it is, where half of it has to stay a height of its own over this one
    static func now(_ content: CGFloat, below screen: CGFloat? = nil) -> CGFloat {
        min(
            nowMost,
            max(216, (content / 12).rounded(.up) * 12 + nowFoot),
            screen.map { $0 * halfShare - 44 } ?? .infinity
        )
    }
    /// As high as that gets, and what of it the buttons and the edges take.
    static let nowMost: CGFloat = 360, nowFoot: CGFloat = 100
    /// Up to the trip's card: a strip of the map with the route stays in sight below it, a narrower one where the card is tall.
    /// - Parameters:
    ///   - card: its lower edge (`AppModel.topCard`), 0 while it is not known yet
    ///   - free: the share of the screen above the sheet at least; none under way, where every step counts
    static func below(card: CGFloat, screen: CGFloat, free: CGFloat = 0.35) -> CGFloat? {
        guard card > 0, screen > 0 else { return nil }
        let edge = max(card + 14, screen * free)
        return (screen - edge - 18).rounded() // (a sheet is 18 points taller than it is asked to be, for the safe area)
    }
    /// Whether half the screen is a height of its own between these two: on a small iPhone the lowest may be as high, or the highest as low.
    static func hasHalf(low: CGFloat, top: CGFloat, screen: CGFloat) -> Bool {
        screen <= 0 || (low + 40 < screen * halfShare && top - 40 > screen * halfShare)
    }
    /// Where the sheet rests for one of the three heights the rest of the app knows. Without a half of its own that is the lowest under
    /// way, where the map matters more, else the top one.
    static func resting(
        at detent: PresentationDetent,
        lowest: PresentationDetent,
        top: PresentationDetent,
        hasHalf: Bool,
        isFollowing: Bool
    ) -> PresentationDetent {
        switch detent {
        case .large: top
        case .peek: lowest
        case .half where !hasHalf: isFollowing ? lowest : top
        default: detent
        }
    }
}

extension EnvironmentValues {
    /// How high the sheet is at half the screen.
    @Entry var halfSheet: CGFloat = 440
}

/// A section's heading in the sheet: "Nearby departures", "Recent", with something to do at its end.
struct SheetHeading<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing().font(.subheadline)
        }
        .padding(.top, 18)
        .padding(.bottom, 6)
    }
}

extension SheetHeading where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) {
        self.init(title) { EmptyView() }
    }
}

extension View {
    /// Puts the head of a card with none of the system's bars over what scrolls. In the sheet over the map it stands at the sheet's own upper
    /// edge and not on the safe area: there is nothing up there to keep clear of, and SwiftUI can leave the head on one from when the sheet
    /// was still on its way up, with an empty strip over the title.
    func cardHead(@ViewBuilder _ head: () -> some View) -> some View {
        modifier(CardHead(head: head()))
    }
}

extension View {
    /// On what scrolls in a card, in place of `softEdges()`: over the map nothing of it is seen behind the card's head, where the system's soft edge alone
    /// leaves large words standing in others. It goes within the head's own lower edge, so that nothing is paler at the start.
    /// - Parameters:
    ///   - head: whether it has one (`cardHead`)
    ///   - foot: nor behind the bar at the foot, where a button floats in it without a ground of its own
    func cardEdges(head: Bool = true, foot: Bool = false) -> some View {
        modifier(CardEdges(hasHead: head, foot: foot))
    }
}

/// (on what scrolls alone, not on the bars: glass has nothing to show in a mask)
private struct CardEdges: ViewModifier {
    let hasHead: Bool
    let foot: Bool
    @Environment(\.page) private var page

    func body(content: Content) -> some View {
        content.softEdges().mask {
            let head = hasHead && page == .map
            Color.black
                .overlay(alignment: .top) { fade(from: .bottom, to: .top).offset(y: -Self.fade).opacity(head ? 1 : 0) }
                .overlay(alignment: .bottom) { fade(from: .top, to: .bottom).offset(y: Self.fade).opacity(foot ? 1 : 0)
                }
                .background { Color.black.ignoresSafeArea(edges: .horizontal) }
                .background { if !head { Color.black.ignoresSafeArea(edges: .top) } }
                .background { if !foot { Color.black.ignoresSafeArea(edges: .bottom) } }
        }
    }

    /// (as high as the least room under the words of a head)
    static let fade: CGFloat = 8
    private func fade(from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [.black, .clear], startPoint: start, endPoint: end).frame(height: Self.fade)
    }
}

private struct CardHead<Head: View>: ViewModifier {
    let head: Head
    @Environment(\.page) private var page

    func body(content: Content) -> some View {
        content.safeAreaBar(edge: .top, spacing: 0) { head }.ignoresSafeArea(
            .container,
            edges: page == .map ? .top : []
        )
    }
}

/// The head of a card in the sheet (a place, a stop, a list): a large name, a grey line, and the buttons at its end, the
/// last of them the close button. Cards that go deeper use the navigation bar instead.
struct SheetHeader<Actions: View>: View {
    let title: Text
    var subtitle: Text?
    var onClose: (() -> Void)?
    @ViewBuilder var actions: () -> Actions

    init(
        _ title: Text,
        subtitle: Text? = nil,
        onClose: (() -> Void)? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onClose = onClose
        self.actions = actions
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                title.font(.title2.bold()).wholeText().accessibilityAddTraits(.isHeader)
                if let subtitle { subtitle.font(.subheadline).foregroundStyle(.secondary).fixedSize(
                    horizontal: false,
                    vertical: true
                ) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            actions()
            if let onClose { CloseButton(action: onClose) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }
}

extension SheetHeader where Actions == EmptyView {
    init(_ title: Text, subtitle: Text? = nil, onClose: (() -> Void)? = nil) {
        self.init(title, subtitle: subtitle, onClose: onClose) { EmptyView() }
    }
}

/// The round ✕ of a card. On the sheet's glass it is a quiet disc, not glass itself.
struct CloseButton: View {
    var label: LocalizedStringKey = "Close"
    let action: () -> Void

    var body: some View { RoundButton("xmark", label: label, action: action) }
}

/// A small round button on a card: close, share, star. Filled where it is what the card is mostly opened for (`SmallCard`).
struct RoundButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let isMain: Bool
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, isMain: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isMain = isMain
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isMain ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.secondary))
                .frame(width: 34, height: 34)
                .background(isMain ? Palette.accent : Palette.quiet, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.feltPlain)
        .padding(-5)
        .accessibilityLabel(label)
    }
}

/// What a screen says when it has nothing to show, or could not load it, with what to do next.
struct SheetNote<Action: View>: View {
    let title: Text
    var detail: Text?
    let symbol: String
    @ViewBuilder var action: () -> Action

    init(_ title: LocalizedStringKey, detail: Text? = nil, symbol: String,
         @ViewBuilder action: @escaping () -> Action)
    {
        self.init(Text(title), detail: detail, symbol: symbol, action: action)
    }
    /// A text that is in the traveller's language already: shown as it is ("50 %", "*" and "_" in it say nothing).
    init(verbatim title: String, detail: Text? = nil, symbol: String, @ViewBuilder action: @escaping () -> Action) {
        self.init(Text(verbatim: title), detail: detail, symbol: symbol, action: action)
    }
    private init(_ title: Text, detail: Text?, symbol: String, @ViewBuilder action: @escaping () -> Action) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
                .padding(
                    .bottom,
                    2
                )
            title.font(.headline)
            if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
            action().padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}

extension SheetNote where Action == EmptyView {
    init(_ title: LocalizedStringKey, detail: Text? = nil, symbol: String) {
        self.init(
            title,
            detail: detail,
            symbol: symbol
        ) { EmptyView() }
    }
    init(verbatim title: String, detail: Text? = nil, symbol: String) {
        self.init(
            verbatim: title,
            detail: detail,
            symbol: symbol
        ) { EmptyView() }
    }
}
