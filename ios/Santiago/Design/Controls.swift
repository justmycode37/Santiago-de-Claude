import SwiftUI

/// The buttons over the map stand together on one piece of glass, as in Apple Maps.
struct MapButtonStack<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0, content: content)
            .frame(width: 48)
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// One button of a `MapButtonStack`, or alone on glass of its own.
struct MapButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var isOn = false
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(isOn ? Palette.accentInk : Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A round button on a piece of glass of its own, over the map.
struct RoundGlassButton: View {
    static let size: CGFloat = 48
    let symbol: String
    let label: LocalizedStringKey
    var isOn = false
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(isOn ? Palette.accentInk : Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.size, height: Self.size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A rounded chip among the content of a sheet: filled in the accent where it is on. (On the map a chip is glass:
/// `.buttonStyle(.glass)`.)
struct ChipStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(ChipLabel())
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .background(on ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.fill.tertiary), in: Capsule())
            .contentShape(Rectangle().inset(by: -4)) // (36 high to look at, 44 to touch)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .animation(.snappy(duration: 0.2), value: on)
    }

    private struct ChipLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) { configuration.icon.imageScale(.small); configuration.title }
        }
    }
}

extension ButtonStyle where Self == ChipStyle {
    static func chip(on: Bool = false) -> ChipStyle { ChipStyle(on: on) }
}

/// The large buttons side by side on a card (Directions, Call, Website, Save), as on an Apple Maps place card: the first is filled.
struct CardAction: View {
    let title: LocalizedStringKey
    let symbol: String
    var prominent = false
    let action: () -> Void

    init(_ title: LocalizedStringKey, symbol: String, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(action: action) { CardActionLabel(title, symbol: symbol, prominent: prominent) }
            .buttonStyle(PressFade())
    }
}

/// How a `CardAction` looks, for what is not a plain button (a `ShareLink`, a `Menu`).
struct CardActionLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    var prominent = false

    init(_ title: LocalizedStringKey, symbol: String, prominent: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                .contentTransition(.symbolEffect(.replace))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(Palette.accentInk))
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(prominent ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.fill.tertiary), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Views side by side, all as wide as the widest needs: `ViewThatFits` sees at once when they do not fit.
struct EqualRow: Layout {
    var spacing = 8.0
    var minWidth = 0.0

    private func width(_ all: Subviews) -> CGFloat { all.map { $0.sizeThatFits(.unspecified).width }.max().map { max($0, minWidth) } ?? 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0)), ideal = width(subviews) * CGFloat(subviews.count) + gaps
        let w = max(proposal.width ?? ideal, 0), each = max((w - gaps) / CGFloat(max(subviews.count, 1)), 0)
        return CGSize(width: w, height: subviews.map { $0.sizeThatFits(.init(width: each, height: nil)).height }.max() ?? 0)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let each = max((b.width - spacing * CGFloat(max(subviews.count - 1, 0))) / CGFloat(max(subviews.count, 1)), 0)
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: b.minX + CGFloat(i) * (each + spacing), y: b.minY), proposal: .init(width: each, height: b.height))
        }
    }
}

/// A tap dims what is pressed, nothing else.
struct PressFade: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A row that is a button: lit while pressed, tappable over its whole width.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background { if configuration.isPressed { Rectangle().fill(.fill.quaternary).padding(.horizontal, -20) } }
    }
}

extension ButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
}

/// The green dot of live data: it breathes slowly, and stays still with Reduce Motion.
struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Image(systemName: "dot.radiowaves.up.forward")
            .font(.caption2.weight(.bold))
            .foregroundStyle(Palette.live)
            .symbolEffect(.variableColor.iterative, options: .repeat(.periodic(delay: 2)), isActive: !still)
            .accessibilityLabel("Live")
    }
}
