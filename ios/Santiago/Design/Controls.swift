import SwiftUI

// The web app's controls. Sizes in its CSS are those here; the names of its classes stand beside them.

// MARK: Over the map

/// A round button over the map (`.fab`).
struct Fab: View {
    static let size: CGFloat = 44
    private let look: FabLabel
    private let label: LocalizedStringKey
    private let action: () -> Void

    init(_ icon: WebIcon, size: CGFloat = 22, line: CGFloat? = nil, label: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) {
        (look, self.label, self.action) = (FabLabel(icon, size: size, line: line, isOn: isOn), label, action)
    }
    /// With a symbol of the system's: for a screen that is not made anew yet.
    init(_ symbol: String, label: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) {
        (look, self.label, self.action) = (FabLabel(symbol, isOn: isOn), label, action)
    }

    var body: some View {
        Button(action: action) { look.sign }
            .buttonStyle(FabStyle(isOn: look.isOn))
            .accessibilityLabel(label)
            .accessibilityAddTraits(look.isOn ? .isSelected : [])
    }
}

/// How a `Fab` looks, for what is not a plain button (a `ShareLink`, a `Menu`).
struct FabLabel: View {
    fileprivate let sign: AnyView
    let isOn: Bool

    init(_ icon: WebIcon, size: CGFloat = 22, line: CGFloat? = nil, isOn: Bool = false) { (sign, self.isOn) = (AnyView(Icon(icon, size: size, line: line)), isOn) }
    init(_ symbol: String, isOn: Bool = false) {
        (sign, self.isOn) = (AnyView(Image(symbol: symbol).font(.system(size: 18, weight: .semibold)).contentTransition(.symbolEffect(.replace))), isOn)
    }

    var body: some View { sign.modifier(FabLook(isOn: isOn, isPressed: false)) }
}

/// A `Fab` round anything: the menu's button, whose dots turn into a cross.
struct FabStyle: PrimitiveButtonStyle {
    var isOn = false
    var haptic: Haptic? = .select

    func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(Look(isOn: isOn)) }

    private struct Look: ButtonStyle {
        let isOn: Bool
        func makeBody(configuration: Configuration) -> some View { configuration.label.modifier(FabLook(isOn: isOn, isPressed: configuration.isPressed)) }
    }
}

private struct FabLook: ViewModifier {
    let isOn: Bool, isPressed: Bool

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn ? Color.white : Palette.icon)
            .frame(width: Fab.size, height: Fab.size)
            .contentShape(Circle())
            .surface(isOn ? Palette.userBlue : isPressed ? Palette.pressed : Palette.barBg, in: Circle())
            .overlay { if isOn, isPressed { Circle().fill(.black.opacity(0.18)) } }
            .animation(.easeInOut(duration: 0.3), value: isOn)
    }
}

/// A chip over the map (`.float-chip`): a capsule with the bar's shadow.
struct FloatChipStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(14.5, 600).foregroundStyle(Palette.accentInk).padding(.horizontal, 16).frame(minHeight: 36)
                .surface(configuration.isPressed ? Palette.pressed : Palette.barBg, in: Capsule())
                .contentShape(Capsule().inset(by: -4))
        }
    }
}

extension PrimitiveButtonStyle where Self == FloatChipStyle {
    static var floatChip: FloatChipStyle { FloatChipStyle() }
}

/// What the app says for a moment (`.toast`), with something to do about it at its end.
struct Toast: View {
    struct Action { let title: Text; let run: () -> Void }
    let text: Text
    var actions: [Action] = []

    var body: some View {
        WrapLayout(spacing: 8) {
            text.type(14).foregroundStyle(Palette.barText).padding(.vertical, actions.isEmpty ? 0 : 6)
            ForEach(actions.indices, id: \.self) { i in
                Button(action: actions[i].run) {
                    actions[i].title.type(14, 700).foregroundStyle(Palette.accentInk).padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(PressFade())
                .padding(.trailing, -6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, actions.isEmpty ? 10 : 4)
        .surface(in: RoundedRectangle(cornerRadius: 18, style: .circular))
    }
}

// MARK: Chips and buttons

/// A chip (`.chip`): grey, navy where it is on.
struct ChipStyle: PrimitiveButtonStyle {
    var on = false
    var haptic: Haptic? = .select

    func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(ChipLook(on: on)) }
}

/// How it looks alone, for a `Menu`: what is chosen in it is felt.
struct ChipLook: ButtonStyle {
    let on: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(ChipLabel())
            .type(14, 600, line: 18.2)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 30)
            .foregroundStyle(on ? Color.white : Palette.barText)
            .background(on ? Palette.navy : Palette.pressed, in: RoundedRectangle(cornerRadius: 15, style: .circular))
            .contentShape(Rectangle().inset(by: -7)) // (30 high to look at, 44 to touch)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }

    private struct ChipLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 5) { configuration.icon.imageScale(.small); configuration.title }
        }
    }
}

extension PrimitiveButtonStyle where Self == ChipStyle {
    /// - Parameter haptic: nil where what comes of the tap is felt
    static func chip(on: Bool = false, haptic: Haptic? = .select) -> ChipStyle { ChipStyle(on: on, haptic: haptic) }
}

/// A button in a sheet (`.pill-btn`).
struct PillStyle: PrimitiveButtonStyle {
    enum Kind {
        case plain
        /// The one a sheet is mostly opened for (`.start`): sun yellow.
        case start
        case small
    }
    var kind = Kind.plain
    var haptic: Haptic? = .select
    var ground = Palette.tonal

    func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(PillLook(kind: kind, ground: ground)) }
}

/// How it looks alone, for a `Menu` or a link.
struct PillLook: ButtonStyle {
    var kind = PillStyle.Kind.plain
    var ground = Palette.tonal
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isStart = kind == .start, isSmall = kind == .small
        configuration.label
            .type(isStart ? 16 : 14, 700)
            .lineLimit(1)
            .padding(.horizontal, isStart ? 20 : isSmall ? 12 : 16)
            .frame(minHeight: isSmall ? 32 : 44)
            .foregroundStyle(isStart ? Palette.onBrand : Palette.ink)
            .background(isStart ? Palette.brand : ground, in: RoundedRectangle(cornerRadius: 22, style: .circular))
            .contentShape(Rectangle().inset(by: isSmall ? -6 : 0))
            .colorMultiply(Color(white: configuration.isPressed ? 0.94 : 1))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

extension PrimitiveButtonStyle where Self == PillStyle {
    static var pill: PillStyle { PillStyle() }
    /// - Parameter ground: `card` in a journey's sheet
    static func pill(_ kind: PillStyle.Kind = .plain, haptic: Haptic? = .select, ground: Color = Palette.tonal) -> PillStyle { PillStyle(kind: kind, haptic: haptic, ground: ground) }
}

extension View {
    /// The one filled button of a sheet (Start, Directions, Continue).
    func mainButton() -> some View { buttonStyle(.pill(.start)) }
}

/// What a page is mostly opened for, at its foot: the filled button, and round ones beside it for the rest.
struct FootBar<Others: View>: View {
    var title: LocalizedStringKey?
    /// For VoiceOver, where the title alone does not say what the button does.
    var spoken: LocalizedStringKey?
    /// With very large text the filled button has a line of its own, over the round ones.
    var stacks = false
    var isBusy = false
    var action: () -> Void = {}
    @ViewBuilder var others: Others
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let isTall = stacks && title != nil && size >= .xxxLarge
        let layout = isTall ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            if let title {
                Button(action: action) { Text(title).minimumScaleFactor(0.6).frame(maxWidth: .infinity) }
                    .mainButton()
                    .disabled(isBusy)
                    .accessibilityLabel(Text(spoken ?? title))
            }
            if isTall { HStack(spacing: 8) { others } } else { others }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// The large buttons side by side on a card. On its way out: a sheet has one `mainButton()` and pills beside it.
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

    init(_ title: LocalizedStringKey, symbol: String, prominent: Bool = false) { (self.title, self.symbol, self.prominent) = (title, symbol, prominent) }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22).contentTransition(.symbolEffect(.replace))
            Text(title).type(12, 700).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        .foregroundStyle(prominent ? Palette.onBrand : Palette.ink)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(prominent ? Palette.brand : Palette.tonal, in: RoundedRectangle(cornerRadius: 16, style: .circular))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .circular))
    }
}

/// A small round button in the head of a sheet: close, back, share, star (`.ps-btn`; 32 instead of 36 in a journey's, `.round-btn`).
struct RoundButton: View {
    private let sign: AnyView
    private let label: LocalizedStringKey
    private let size: CGFloat
    private let ground: Color
    private let ink: Color
    private let haptic: Haptic?
    private let action: () -> Void

    /// - Parameter haptic: nil where what comes of the tap is felt
    init(_ icon: WebIcon, size: CGFloat = 36, glyph: CGFloat = 18, line: CGFloat? = 2.4, ground: Color = Palette.tonal, ink: Color = Palette.ink, haptic: Haptic? = .select,
         label: LocalizedStringKey, action: @escaping () -> Void) {
        (sign, self.label, self.size, self.ground, self.ink, self.haptic, self.action) = (AnyView(Icon(icon, size: glyph, line: line)), label, size, ground, ink, haptic, action)
    }
    /// With a symbol of the system's, yellow where it is what the card is mostly opened for: for a screen that is not made anew yet.
    init(_ symbol: String, label: LocalizedStringKey, isMain: Bool = false, action: @escaping () -> Void) {
        (sign, self.label, size, haptic, self.action) = (AnyView(Image(systemName: symbol).font(.system(size: 15, weight: .semibold))), label, 36, .select, action)
        (ground, ink) = isMain ? (Palette.brand, Palette.onBrand) : (Palette.tonal, Palette.ink)
    }

    var body: some View {
        Button(action: action) { sign }.buttonStyle(Style(size: size, ground: ground, ink: ink, haptic: haptic)).accessibilityLabel(label)
    }

    private struct Style: PrimitiveButtonStyle {
        let size: CGFloat, ground: Color, ink: Color, haptic: Haptic?
        func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(Look(size: size, ground: ground, ink: ink)) }
    }
    private struct Look: ButtonStyle {
        let size: CGFloat, ground: Color, ink: Color
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(ink).frame(width: size, height: size)
                .background(configuration.isPressed && ground != Palette.brand ? Palette.tonal2 : ground, in: Circle())
                .contentShape(Circle().inset(by: (size - 44) / 2))
                .opacity(isEnabled ? 1 : 0.35)
        }
    }
}

/// The round ✕ of a sheet.
struct CloseButton: View {
    var label: LocalizedStringKey = "Close"
    let action: () -> Void

    var body: some View { RoundButton(WebIcon.Card.close, label: label, action: action) }
}

/// A tap dims what is pressed, nothing else.
struct PressFade: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(PressFadeLook()) }
}

/// How it looks alone, for a `Menu` or a link.
struct PressFadeLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Words alone that are a button: as `PressFade`, and underlined where the traveller has asked iOS for Button Shapes. Not for a row, a card
/// or a chip, which have a shape.
struct WordsButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(WordsLook()) }
}

private struct WordsLook: ButtonStyle {
    @Environment(\.accessibilityShowButtonShapes) private var showsShape

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.underline(showsShape).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension PrimitiveButtonStyle where Self == WordsButtonStyle {
    static var words: WordsButtonStyle { WordsButtonStyle() }
}

/// A row that is a button: grey while pressed, over its whole width.
struct RowButtonStyle: PrimitiveButtonStyle {
    /// How far the grey goes beyond the row on either side.
    var bleed: CGFloat = 20
    var ground = Palette.pressed

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(RowLook(bleed: bleed, ground: ground)) }
}

private struct RowLook: ButtonStyle {
    let bleed: CGFloat, ground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background { if configuration.isPressed { ground.padding(.horizontal, -bleed) } }
    }
}

extension PrimitiveButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
    static func row(bleed: CGFloat, _ ground: Color = Palette.pressed) -> RowButtonStyle { RowButtonStyle(bleed: bleed, ground: ground) }
}

// MARK: Small signs

/// The dot before a time that is known live.
struct LiveDot: View {
    var body: some View { Circle().fill(Color(hex: 0x139868)).frame(width: 7, height: 7).accessibilityLabel("Live") }
}

/// Grey that shimmers while something is loading (`.skeleton`).
struct Skeleton: View {
    var height: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var isOver = false

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .circular).fill(Palette.tonal)
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [Palette.tonal, Palette.tonal2, Palette.tonal], startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 1.2)
                        .offset(x: g.size.width * (isOver ? 1.2 : -1.4))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .circular))
            .frame(height: height)
            .padding(8)
            .onAppear { if !still { withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { isOver = true } } }
            .accessibilityHidden(true)
    }
}
