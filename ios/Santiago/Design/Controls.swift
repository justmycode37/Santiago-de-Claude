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
    /// With a symbol of the system's: over the station in 3D.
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
                .surface(configuration.isPressed ? Palette.pressed : Palette.barBg, in: Capsule(style: .circular))
                .contentShape(Capsule(style: .circular).inset(by: -4))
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
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { words; buttons }
            VStack(spacing: -6) {
                words.padding(.top, actions.isEmpty ? 0 : 6)
                if !actions.isEmpty { HStack(spacing: 8) { buttons } }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, actions.isEmpty ? 10 : 4)
        .surface(in: RoundedRectangle(cornerRadius: 18, style: .circular))
        // (it begins in the middle of the screen, `left: 50%`, and has the room from there on; very large text needs more)
        .frame(maxWidth: typeSize.isAccessibilitySize ? nil : app.screen.size.width / 2)
    }

    private var words: some View { text.type(14).foregroundStyle(Palette.barText).multilineTextAlignment(.center) }

    private var buttons: some View {
        ForEach(actions.indices, id: \.self) { i in
            Button(action: actions[i].run) {
                actions[i].title.type(14, 700).foregroundStyle(Palette.accentInk).padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(PressFade())
            .padding(.trailing, -6)
        }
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
    var ground = Palette.card

    func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(PillLook(kind: kind, ground: ground)) }
}

/// How it looks alone, for a `Menu` or a link.
struct PillLook: ButtonStyle {
    var kind = PillStyle.Kind.plain
    var ground = Palette.card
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
    static func pill(_ kind: PillStyle.Kind = .plain, haptic: Haptic? = .select, ground: Color = Palette.card) -> PillStyle { PillStyle(kind: kind, haptic: haptic, ground: ground) }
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

/// A button of a card on the map, ink all over (`.pf-go`, `.pf-3d`); its icon is 16 wide.
struct MapCardButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.labelStyle(SignAndWords(spacing: 6))
                .type(14, 600, line: 18.2)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .foregroundStyle(Palette.barBg)
                .background(Palette.barText, in: RoundedRectangle(cornerRadius: 22, style: .circular))
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

extension PrimitiveButtonStyle where Self == MapCardButtonStyle {
    static var mapCard: MapCardButtonStyle { MapCardButtonStyle() }
}

/// What can be done with the place of a card (`.ps-action`), one beside the other in a `FadingRow`; its icon is 17 wide.
struct PlaceActionStyle: PrimitiveButtonStyle {
    /// What the card is mostly opened for.
    var isMain = false

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(PlaceActionLook(isMain: isMain)) }
}

/// How it looks alone, for a `Menu` or a link.
struct PlaceActionLook: ButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(SignAndWords(spacing: 6))
            .type(14, 600, line: 18.2)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .foregroundStyle(isMain ? .white : Palette.accentInk)
            .background(isMain ? Palette.userBlue : Palette.tonal, in: RoundedRectangle(cornerRadius: 18, style: .circular))
            .contentShape(Rectangle().inset(by: -4))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// An icon and its words, `spacing` apart.
struct SignAndWords: LabelStyle {
    let spacing: CGFloat
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: spacing) { configuration.icon; configuration.title } }
}

/// A small round button in the head of a sheet: close, back, share, star (`.ps-btn`; 32 instead of 36 in a journey's, `.round-btn`).
struct RoundButton: View {
    private let sign: AnyView
    private let label: LocalizedStringKey
    private let look: Look
    private let haptic: Haptic?
    private let action: () -> Void

    /// - Parameter floats: over what scrolls under it (`.ps-head.bare`)
    /// - Parameter haptic: nil where what comes of the tap is felt
    init(_ icon: WebIcon, size: CGFloat = 36, glyph: CGFloat = 18, line: CGFloat? = 2.4, ground: Color = Palette.tonal, ink: Color = Palette.ink, haptic: Haptic? = .select,
         label: LocalizedStringKey, floats: Bool = false, action: @escaping () -> Void) {
        (sign, self.label, self.haptic, self.action) = (AnyView(Icon(icon, size: glyph, line: line)), label, haptic, action)
        look = Look(size: size, ground: floats ? Palette.surface : ground, ink: ink, floats: floats)
    }

    var body: some View {
        Button(action: action) { sign }.buttonStyle(Style(look: look, haptic: haptic)).accessibilityLabel(label)
    }

    private struct Style: PrimitiveButtonStyle {
        let look: Look, haptic: Haptic?
        func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(look) }
    }
    private struct Look: ButtonStyle {
        let size: CGFloat, ground: Color, ink: Color, floats: Bool
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(ink).frame(width: size, height: size)
                .background {
                    Circle().fill(configuration.isPressed && ground != Palette.brand ? Palette.tonal2 : ground)
                        .shadow(color: .black.opacity(floats ? 0.3 : 0), radius: 2, y: 1)
                }
                .contentShape(Circle().inset(by: (size - 44) / 2))
                .opacity(isEnabled ? 1 : 0.35)
        }
    }
}

/// The round ✕ of a sheet.
struct CloseButton: View {
    var label: LocalizedStringKey = "Close"
    var floats = false
    let action: () -> Void

    var body: some View { RoundButton(WebIcon.Card.close, label: label, floats: floats, action: action) }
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
    var pressed = Palette.pressed

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(RowLook(bleed: bleed, pressed: pressed)) }
}

private struct RowLook: ButtonStyle {
    let bleed: CGFloat, pressed: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background { if configuration.isPressed { pressed.padding(.horizontal, -bleed) } }
    }
}

extension PrimitiveButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
    static func row(bleed: CGFloat, pressed: Color = Palette.pressed) -> RowButtonStyle { RowButtonStyle(bleed: bleed, pressed: pressed) }
}

// MARK: A row that scrolls sideways

/// Chips or pictures in one row. At an edge with more beyond it it fades out (the web's `edge-fade`).
struct FadingRow<Content: View>: View {
    var spacing: CGFloat = 8
    var insets = EdgeInsets()
    @ViewBuilder var content: Content
    /// How far it is scrolled, 0 … 1; nil: all of it is there.
    @State private var at: CGFloat?

    var body: some View {
        ScrollView(.horizontal) { HStack(spacing: spacing) { content }.padding(insets) }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat?.self) { g in
                let room = g.contentSize.width - g.containerSize.width
                return room > 1 ? min(1, max(0, g.contentOffset.x / room)) : nil
            } action: { _, now in at = now }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: at.map { min(1, $0 / 0.12) * 24 } ?? 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: at.map { min(1, (1 - $0) / 0.12) * 24 } ?? 0)
                }
            }
    }
}

// MARK: Fields

extension View {
    /// On a text field: what it says is chosen as soon as it is typed in, so that the first letter takes its place (`input.select()`).
    func selectsAll(_ isOn: Bool = true) -> some View {
        // (said by UIKit once the field has the keyboard and its cursor, and before any letter)
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard isOn, let field = note.object as? UITextField else { return }
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }
    }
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
            .padding([.horizontal, .top], 8) // (margins that lie over each other)
            .onAppear { if !still { withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { isOver = true } } }
            .accessibilityHidden(true)
    }
}
