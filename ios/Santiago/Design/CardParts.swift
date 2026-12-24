import SwiftUI

// What the web's sheets of places, hikes and a ski day are made of (`.kj .ps-*` in index.html): rows of a list, a card's title, its strip of
// buttons, its lines of facts. The head over them is `SheetHeader`.

/// A row of a list (`.ps-row`): a sign, a name, a line under it. Grey while pressed, a line over all but the first.
struct CardRow<Sign: View>: View {
    let name: Text
    var line: Text?
    var isFirst = false
    let action: () -> Void
    @ViewBuilder var sign: () -> Sign
    @Environment(\.dynamicTypeSize) private var size

    init(_ name: Text, line: Text? = nil, isFirst: Bool = false, action: @escaping () -> Void, @ViewBuilder sign: @escaping () -> Sign) {
        (self.name, self.line, self.isFirst, self.action, self.sign) = (name, line, isFirst, action, sign)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst { Palette.line.frame(height: 1) }
            Button(action: action) {
                HStack(spacing: 12) {
                    sign()
                    VStack(alignment: .leading, spacing: 2) {
                        name.type(16, 700, line: 21).foregroundStyle(Palette.ink)
                        if let line { line.type(13.5, line: 18).foregroundStyle(Palette.ink2) }
                    }
                    .lineLimit(size.isAccessibilitySize ? 3 : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .buttonStyle(.row(bleed: 0, pressed: Palette.tonal))
        }
    }
}

extension CardRow where Sign == EmptyView {
    init(_ name: Text, line: Text? = nil, isFirst: Bool = false, action: @escaping () -> Void) { self.init(name, line: line, isFirst: isFirst, action: action) { EmptyView() } }
}

/// What a list says when there is nothing in it, or not yet (`.ps-empty`).
struct CardEmpty: View {
    let text: Text
    var body: some View { text.type(16).foregroundStyle(Palette.ink3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 18) }
}

/// The small heading over a part of a list (`.hk-h`, `.sd-h`).
struct CardHeading: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).textCase(.uppercase).type(12, 600, line: 16, tracking: 0.24).foregroundStyle(Palette.ink3).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .padding(.horizontal, 16)
            .padding(.bottom, 2)
    }
}

/// Where what a card says is from (`.ps-attr`).
struct CardCredit: View {
    let text: Text
    var body: some View {
        text.type(11).foregroundStyle(Palette.ink3).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .padding(.top, 10).padding(.horizontal, 16).padding(.bottom, 18)
    }
}

/// A card's buttons side by side (`.ps-actions`); they go on to the side where there are more than fit.
struct CardActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) { content }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

/// A button's words and their icon in `CardActions`.
struct CardActionTitle: View {
    let title: Text
    var icon: WebIcon?

    init(_ title: LocalizedStringKey, icon: WebIcon? = nil) { (self.title, self.icon) = (Text(title), icon) }

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Icon(icon, size: 17, line: 2.2) }
            title
        }
    }
}

/// How such a button looks (`.ps-action`); `isMain`: the blue one (`.primary`).
struct CardActionStyle: PrimitiveButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(CardActionLook(isMain: isMain)) }
}

/// How it looks alone, for a `Menu` or a `ShareLink`.
struct CardActionLook: ButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.type(14, 600, line: 18.2).lineLimit(1)
            .foregroundStyle(isMain ? Color.white : Palette.accentInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(isMain ? Palette.userBlue : Palette.tonal, in: RoundedRectangle(cornerRadius: 18, style: .circular))
            .contentShape(Rectangle().inset(by: -4))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension PrimitiveButtonStyle where Self == CardActionStyle {
    static var cardAction: CardActionStyle { CardActionStyle() }
    static func cardAction(isMain: Bool) -> CardActionStyle { CardActionStyle(isMain: isMain) }
}

/// One line of a card's facts (`.ps-info > li`): an icon, and what it says. A line under it; the first has one over it (`CardFacts`).
struct CardFact<Content: View>: View {
    let icon: WebIcon
    /// The whole line is a button, with an arrow at its end.
    var action: (() -> Void)?
    @ViewBuilder let content: Content

    init(_ icon: WebIcon, action: (() -> Void)? = nil, @ViewBuilder content: () -> Content) { (self.icon, self.action, self.content) = (icon, action, content()) }

    var body: some View {
        VStack(spacing: 0) {
            if let action { Button(action: action) { line }.buttonStyle(.row(bleed: 0, pressed: Palette.tonal)) } else { line }
            Palette.line.frame(height: 1)
        }
    }

    private var line: some View {
        HStack(alignment: action == nil ? .top : .center, spacing: 14) {
            Icon(icon, size: 20, line: 2).foregroundStyle(Palette.accentInk)
            VStack(alignment: .leading, spacing: action == nil ? 0 : 2) { content }.type(14.5, line: 20).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if action != nil { Icon(WebIcon.K.right, size: 18, line: 2).foregroundStyle(Palette.ink3) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// A card's facts under each other (`.ps-info`).
struct CardFacts<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Palette.line.frame(height: 1)
            content
        }
        .padding(.top, 4)
    }
}

/// Figures side by side, "12.3 km" over "Distance" (`.hk-stats`); below each other where they do not fit.
struct CardFigures: View {
    let all: [(value: String, label: LocalizedStringKey)]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(all.indices, id: \.self) { i in
                    if i > 0 { Spacer(minLength: 8) }
                    figure(all[i])
                }
            }
            VStack(alignment: .leading, spacing: 8) { ForEach(all.indices, id: \.self) { figure(all[$0]) } }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func figure(_ f: (value: String, label: LocalizedStringKey)) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: f.value).type(17, 700, line: 22).foregroundStyle(Palette.ink)
            Text(f.label).type(12, line: 16).foregroundStyle(Palette.ink3)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A field on a sheet (`.hk-search`, `.sd-search`): grey, 44 high, the keyboard's button searches.
struct CardField: View {
    let prompt: LocalizedStringKey
    let label: LocalizedStringKey?
    @Binding var text: String
    var isTyping: FocusState<Bool>.Binding
    /// Room for an icon before the words.
    let leading: CGFloat
    let promptColor: Color

    init(_ prompt: LocalizedStringKey, label: LocalizedStringKey? = nil, text: Binding<String>, isTyping: FocusState<Bool>.Binding, leading: CGFloat = 14, promptColor: Color = Palette.ink3) {
        (self.prompt, self.label, _text, self.isTyping, self.leading, self.promptColor) = (prompt, label, text, isTyping, leading, promptColor)
    }

    var body: some View {
        HStack(spacing: 0) {
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(promptColor))
                .type(16).foregroundStyle(Palette.ink).tint(Palette.accentInk)
                .focused(isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityLabel(label ?? prompt)
            if !text.isEmpty {
                Button { text = "" } label: { ClearDisc() }
                    .buttonStyle(PressFade())
                    .padding(.trailing, -14)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.leading, leading)
        .padding(.trailing, 14)
        .frame(minHeight: 44)
        .background(Palette.tonal, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        .contentShape(Rectangle())
        .onTapGesture { isTyping.wrappedValue = true }
    }
}
