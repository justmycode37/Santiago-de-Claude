import SwiftUI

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
        Button(action: action) { RoundGlassLabel(symbol, isOn: isOn) }
            .buttonStyle(.feltPlain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// How a `RoundGlassButton` looks, for what is not a plain button (a `ShareLink`, a `Menu`).
struct RoundGlassLabel: View {
    let symbol: String
    var isOn = false
    @ScaledMetric(relativeTo: .body) private var size = 18.0
    @Environment(\.accessibilityReduceMotion) private var still

    init(_ symbol: String, isOn: Bool = false) {
        (self.symbol, self.isOn) = (symbol, isOn)
    }

    var body: some View {
        Image(symbol: symbol)
            .font(.system(
                size: min(max(size, 18), 24),
                weight: .medium
            )) // (grows with the text as far as the circle has room)
            .foregroundStyle(isOn ? Palette.accentInk : Color.primary)
            .contentTransition(still ? .opacity : .symbolEffect(.replace))
            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            .contentShape(Circle())
            .contrastEdge(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

extension View {
    /// The outline of a glass button with Increase Contrast on: on a ground of its own colour the glass has no edge anybody could see.
    /// Before `glassEffect`: a `GlassEffectContainer` draws its glass over what comes after.
    func contrastEdge(_ shape: some InsettableShape) -> some View {
        modifier(ContrastEdge(shape: shape))
    }
}

private struct ContrastEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if contrast == .increased { shape.strokeBorder(Palette.line, lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

/// A rounded chip among the content of a sheet: filled in the accent where it is on. (On the map a chip is glass:
/// `.buttonStyle(.glass)`.)
struct ChipStyle: PrimitiveButtonStyle {
    var on = false
    var haptic: Haptic? = .select

    func makeBody(configuration: Configuration) -> some View {
        configuration.felt(haptic).buttonStyle(ChipLook(on: on))
    }
}

/// How it looks alone, for a `Menu`: what is chosen in it is felt.
struct ChipLook: ButtonStyle {
    let on: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(ChipLabel())
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(on ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.primary))
            .background(on ? Palette.accent : Palette.quiet, in: Capsule())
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

extension PrimitiveButtonStyle where Self == ChipStyle {
    /// - Parameter haptic: nil where what comes of the tap is felt
    static func chip(on: Bool = false, haptic: Haptic? = .select) -> ChipStyle {
        ChipStyle(on: on, haptic: haptic)
    }
}

extension View {
    /// The one filled button of a screen (Start, Directions, Continue): a large glass capsule in the accent.
    func mainButton() -> some View {
        modifier(MainButton())
    }
}

/// A capsule for one or two lines. Around three and more its ends would run into the words: a rounded rectangle.
struct MainButton: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    @State private var isBlock = false

    func body(content: Content) -> some View {
        content
            .buttonStyle(.feltProminent).buttonBorderShape(isBlock ? .roundedRectangle(radius: Self.radius) : .capsule)
            .controlSize(.large)
            .tint(Palette.accent).foregroundStyle(Palette.onAccent)
            .onGeometryChange(for: Bool.self) { [line] in
                Self.isBlock(height: $0.size.height, line: line)
            } action: { isBlock = $0 }
    }

    static let radius: CGFloat = 28
    /// Over and under the words of a large button, together.
    private static let room: CGFloat = 28
    static func isBlock(height: CGFloat, line: CGFloat) -> Bool {
        height > room + line * 2.6
    }
}

/// What a page is mostly opened for, floating at its foot over the blurred edge: one filled capsule, and round buttons beside it for the rest.
struct FootBar<Others: View>: View {
    var title: LocalizedStringKey?
    /// For VoiceOver, where the title alone does not say what the button does.
    var spoken: LocalizedStringKey?
    /// With very large text the filled button has a line of its own, over the round ones, where its words need more than one beside them.
    var stacks = false
    var isBusy = false
    var action: () -> Void = {}
    @ViewBuilder var others: Others
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if stacks, title != nil, size >= .xxxLarge {
                ViewThatFits(in: .horizontal) {
                    beside
                    VStack(spacing: 10) {
                        main
                        HStack(spacing: 10) { others }
                    }
                }
            } else { beside }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var beside: some View {
        HStack(spacing: 10) {
            main
            others
        }
    }

    @ViewBuilder private var main: some View {
        if let title {
            Button(action: action) {
                Text(title).fontWeight(.semibold).multilineTextAlignment(.center)
                    .lineLimit(size.isAccessibilitySize ? 4 : 2).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
            }
            .mainButton()
            .disabled(isBusy)
            .accessibilityLabel(Text(spoken ?? title))
        }
    }
}

/// The large buttons side by side on a card. On its way out: a screen has one `mainButton()` and round buttons beside it (`FootBar`).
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
    @Environment(\.accessibilityReduceMotion) private var still

    init(_ title: LocalizedStringKey, symbol: String, prominent: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                .contentTransition(still ? .opacity : .symbolEffect(.replace))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        .foregroundStyle(prominent ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(Palette.accentInk))
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(
            prominent ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.fill.tertiary),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A tap dims what is pressed, nothing else.
struct PressFade: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(PressFadeLook())
    }
}

/// How it looks alone, for a `Menu` or a link.
struct PressFadeLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Words alone that are a button, in the accent: as `PressFade`, and underlined where the traveller has asked iOS for Button Shapes. Not for a
/// row, a card or a chip, which have a shape.
struct WordsButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(WordsLook())
    }
}

private struct WordsLook: ButtonStyle {
    @Environment(\.accessibilityShowButtonShapes) private var showsShape

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.underline(showsShape).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// Words alone on a line that can be tapped: a line high to look at, 44 to touch. For what is in a button's or a link's label.
    func wordsReach() -> some View {
        contentShape([.interaction, .accessibility], Rectangle().inset(by: -12))
    }
}

extension PrimitiveButtonStyle where Self == WordsButtonStyle {
    static var words: WordsButtonStyle { WordsButtonStyle() }
}

/// A row that is a button: lit while pressed, tappable over its whole width.
struct RowButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(RowLook())
    }
}

private struct RowLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background { if configuration.isPressed { Rectangle().fill(.fill.quaternary).padding(.horizontal, -20) } }
    }
}

extension PrimitiveButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
}

/// A row that opens what is under it, with the small grey arrow the other rows have. (The system's is large and black outside a list.)
struct QuietDisclosure: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(still ? nil : .snappy) { configuration.isExpanded.toggle() } } label: {
                HStack(spacing: 8) {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 180 : 0)).accessibilityHidden(true)
                }
            }
            .buttonStyle(.row)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content }
        }
    }
}

extension DisclosureGroupStyle where Self == QuietDisclosure {
    static var quiet: QuietDisclosure { QuietDisclosure() }
}

/// The sign of live data: it breathes slowly, and stays still with Reduce Motion.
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

extension View {
    /// The symbol in front of a row's words: its column grows with the letters, and at the accessibility sizes it goes and the words have the row (as `SettingLabel`).
    /// - Parameter width: at the normal text size
    func rowSymbol(width: CGFloat = 28) -> some View {
        modifier(RowSymbol(width: width))
    }
}

private struct RowSymbol: ViewModifier {
    let width: CGFloat
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if !size.isAccessibilitySize { content.frame(width: width * max(1, scale)).accessibilityHidden(true) }
    }
}
