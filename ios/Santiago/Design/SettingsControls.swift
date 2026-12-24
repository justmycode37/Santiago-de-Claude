import SwiftUI

// The rows of the web's settings and add-ons (`.set-…` in index.html): groups of rows on `spCard`, with the page `spBg` behind.

/// A page behind a row of the settings (`.lang-page`): the way back stays at the top, the title goes with what is under it.
struct SetPage<Top: View, Content: View>: View {
    let title: Text
    /// The page it goes back to.
    let back: Text
    /// Stays under the way back (the search of the languages).
    @ViewBuilder let top: Top
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: Text, back: Text = Text("Settings"), @ViewBuilder top: () -> Top, @ViewBuilder content: () -> Content) {
        (self.title, self.back, self.top, self.content) = (title, back, top(), content())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                title.type(34, 700, line: 37.4, tracking: 0.34).foregroundStyle(Palette.barText).fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 4, leading: 0, bottom: 12, trailing: 0))
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                Button { dismiss() } label: {
                    HStack(spacing: 2) { Icon(WebIcon.Bar.back, size: 24, line: 2.6); back.type(17) }
                        .padding(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 10)).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.setButton)
                .accessibilityLabel(Text("Back"))
                .accessibilityHint(back)
                .padding(.leading, -10)
                .frame(maxWidth: .infinity, alignment: .leading)
                top
            }
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
            .background(Palette.spBg.ignoresSafeArea())
        }
        .background(Palette.spBg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar) // (not only its button: the swipe back from the edge stays)
    }
}

extension SetPage where Top == EmptyView {
    init(_ title: Text, back: Text = Text("Settings"), @ViewBuilder content: () -> Content) { self.init(title, back: back, top: { EmptyView() }, content: content) }
}

/// The words over a group (`.set-head`), with something to do at their end (`.set-headrow`).
struct SetHead<Link: View>: View {
    let title: Text
    /// Below something that keeps its own distance.
    let isFirst: Bool
    @ViewBuilder let link: Link

    init(_ title: Text, isFirst: Bool = false, @ViewBuilder link: () -> Link) { (self.title, self.isFirst, self.link) = (title, isFirst, link()) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            title.textCase(.uppercase).type(13, tracking: 0.26).foregroundStyle(Palette.barSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            link.type(15).buttonStyle(.setButton)
        }
        .padding(EdgeInsets(top: isFirst ? 0 : 28, leading: 16, bottom: Link.self == EmptyView.self ? 8 : 15, trailing: 16))
    }
}

extension SetHead where Link == EmptyView {
    init(_ title: LocalizedStringKey, isFirst: Bool = false) { self.init(Text(title), isFirst: isFirst) }
    init(_ title: Text, isFirst: Bool = false) { self.init(title, isFirst: isFirst) { EmptyView() } }
}

/// The small print under a group (`.set-foot`).
struct SetFoot: View {
    let text: Text
    init(_ text: Text) { self.text = text }
    init(_ text: LocalizedStringKey) { self.init(Text(text)) }

    var body: some View {
        text.type(13, line: 18.2).foregroundStyle(Palette.barSecondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
    }
}

/// The card a group's rows are on (`.set-group`).
struct SetGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }.padding(.vertical, 4).frame(maxWidth: .infinity)
            .background(Palette.spCard, in: RoundedRectangle(cornerRadius: 20))
    }
}

/// A row (`.set-row`): its tile, its words, and what it sets at the end. With a switch the whole row turns it: `SetSwitch`; one that leads
/// further is a `Button` round it with `.buttonStyle(.setRow)` and `SetChevron` at its end.
struct SetRow<Accessory: View>: View {
    let icon: WebIcon?
    let title: Text
    var note: Text?
    @ViewBuilder let accessory: Accessory

    init(_ icon: WebIcon?, _ title: Text, note: Text? = nil, @ViewBuilder accessory: () -> Accessory) {
        (self.icon, self.title, self.note, self.accessory) = (icon, title, note, accessory())
    }

    var body: some View {
        HStack(spacing: 14) {
            if let icon { IconTile(icon: icon) }
            VStack(alignment: .leading, spacing: 2) {
                title.type(17, line: 21.25).foregroundStyle(Palette.barText)
                if let note { note.type(13, line: 17.55).foregroundStyle(Palette.barSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

extension SetRow where Accessory == EmptyView {
    init(_ icon: WebIcon?, _ title: Text, note: Text? = nil) { self.init(icon, title, note: note) { EmptyView() } }
}

/// A row that turns something on and off.
struct SetSwitch: View {
    let icon: WebIcon?
    let title: Text
    var note: Text?
    @Binding var isOn: Bool

    init(_ icon: WebIcon?, _ title: Text, note: Text? = nil, isOn: Binding<Bool>) { (self.icon, self.title, self.note, _isOn) = (icon, title, note, isOn) }

    var body: some View {
        Button { isOn.toggle() } label: {
            SetRow(icon, title, note: note) { SwitchKnob(isOn: isOn) }
        }
        .buttonStyle(SwitchPress())
        .haptic(trigger: isOn) { _, on in .toggle(on) }
        .accessibilityRepresentation { Toggle(isOn: $isOn) { title; if let note { note } } }
    }
}

/// The web's switch (`.switch`), for a `Toggle` that stands elsewhere.
struct WebSwitch: ToggleStyle {
    /// Without its label, which stands beside it.
    var isAlone = false

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 14) {
                if !isAlone { configuration.label.frame(maxWidth: .infinity, alignment: .leading) }
                SwitchKnob(isOn: configuration.isOn)
            }
            .contentShape(Rectangle().inset(by: isAlone ? -7 : 0))
        }
        .buttonStyle(SwitchPress())
        .haptic(trigger: configuration.isOn) { _, on in .toggle(on) }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

/// Hands on that the row is pressed: the knob is wider then.
private struct SwitchPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.environment(\.isSwitchPressed, configuration.isPressed) }
}

private extension EnvironmentValues {
    @Entry var isSwitchPressed = false
}

private struct SwitchKnob: View {
    let isOn: Bool
    @Environment(\.isSwitchPressed) private var isPressed
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Capsule().fill(isOn ? Palette.userBlue : Palette.spOff)
            .frame(width: 51, height: 31)
            .overlay(alignment: .leading) {
                Capsule().knob().frame(width: isPressed ? 33 : 27, height: 27).offset(x: isOn ? (isPressed ? 16 : 22) : 2)
            }
            .animation(still ? nil : WebCurve.spring.animation(0.3), value: isOn)
            .animation(still ? nil : .easeInOut(duration: 0.2), value: isPressed)
            .opacity(isEnabled ? 1 : 0.5)
    }
}

private extension Shape {
    func knob() -> some View { fill(.white.shadow(.drop(color: .black.opacity(0.15), radius: 4, y: 3)).shadow(.drop(color: .black.opacity(0.16), radius: 0.5, y: 1))) }
}

/// The arrow at the end of a row that leads further (`.set-chev`).
struct SetChevron: View {
    var body: some View { Icon(WebIcon.Settings.chevron, size: 14, line: 2.6).foregroundStyle(Palette.barSecondary).opacity(0.7).padding(.leading, -6) }
}

/// What is chosen in a row that leads further (`.set-value`).
struct SetValue: View {
    let text: Text
    init(_ text: Text) { self.text = text }

    var body: some View { text.type(17).lineLimit(1).foregroundStyle(Palette.barSecondary) }
}

/// One of a few, chosen from a menu (`.set-choice select`, `.set-pick`).
struct SetSelect<Value: Hashable>: View {
    let label: Text
    @Binding var value: Value
    let choices: [(value: Value, title: Text)]

    var body: some View {
        Menu {
            Picker(selection: $value) { ForEach(choices, id: \.value) { $0.title.tag($0.value) } } label: { label }
        } label: {
            HStack(spacing: 6) {
                (choices.first { $0.value == value }?.title ?? Text(verbatim: "")).type(16).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.web(11, 600)).foregroundStyle(Palette.barSecondary)
            }
            .foregroundStyle(Palette.barText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 6))
        }
        .haptic(.select, trigger: value)
        .accessibilityLabel(label)
        .accessibilityValue(choices.first { $0.value == value }?.title ?? Text(verbatim: ""))
    }
}

/// − and + (`.set-stepper`).
struct SetStepper: View {
    let less: LocalizedStringKey, more: LocalizedStringKey
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    var body: some View {
        HStack(spacing: 8) {
            button(WebIcon.Settings.minus, less, by: -step)
            button(WebIcon.Settings.plus, more, by: step)
        }
        .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 10))
    }

    private func button(_ icon: WebIcon, _ label: LocalizedStringKey, by change: Int) -> some View {
        Button { value = min(range.upperBound, max(range.lowerBound, value + change)) } label: { Icon(icon, size: 16, line: 2).frame(width: 48, height: 44).contentShape(Rectangle()) }
            .buttonStyle(Press())
            .foregroundStyle(Palette.barText)
            .disabled(change < 0 ? value <= range.lowerBound : value >= range.upperBound)
            .accessibilityLabel(label)
    }

    private struct Press: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }
        private struct Look: ButtonStyle {
            @Environment(\.isEnabled) private var isEnabled
            func makeBody(configuration: Configuration) -> some View {
                configuration.label.opacity(isEnabled ? 1 : 0.3).background(configuration.isPressed ? Palette.spFill : .clear, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

/// A slider over a few stops (`.set-track`): it follows the finger and comes to rest on the nearest when it is let go.
struct SetSlider: View {
    let label: Text
    @Binding var stop: Int
    /// What each stop is called; as many as there are.
    let names: [Text]
    /// The nearest one while the finger is on it.
    var onNear: (Int) -> Void = { _ in }
    @State private var drag: CGFloat?
    @State private var near = 0
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    private let height: CGFloat = 31

    var body: some View {
        GeometryReader { g in
            let way = g.size.width - height, last = CGFloat(names.count - 1), at = drag ?? CGFloat(stop) / last
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.spRail).frame(height: height)
                Capsule().fill(Palette.userBlue).frame(width: height + way * at, height: height)
                ForEach(names.indices, id: \.self) { i in
                    Circle().fill(.white).frame(width: 8, height: 8)
                        .overlay { if scheme == .light { Circle().inset(by: -0.75).stroke(Color(hex: 0x3C3C43, opacity: 0.35), lineWidth: 1.5) } }
                        .offset(x: height / 2 + way * CGFloat(i) / last - 4)
                }
                Circle().knob().frame(width: 27, height: 27).scaleEffect(drag == nil ? 1 : 1.08).offset(x: height / 2 + way * at - 13.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let to = min(1, max(0, (v.location.x - height / 2) / way)), isFirst = drag == nil, new = Int((to * last).rounded())
                withAnimation(isFirst && !still ? WebCurve.spring.animation(0.35) : nil) { drag = to }
                if isFirst || new != near { near = new; onNear(new) }
            }.onEnded { _ in
                withAnimation(still ? nil : WebCurve.spring.animation(0.35)) { (stop, drag) = (near, nil) }
            })
            .haptic(.select, trigger: near) { _, _ in drag != nil }
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(names[stop])
        .accessibilityAdjustableAction { way in
            switch way {
            case .increment: stop = min(names.count - 1, stop + 1)
            case .decrement: stop = max(0, stop - 1)
            @unknown default: break
            }
        }
    }
}

/// Words alone that do something, in a row of their own (`.set-reset`; under other rows with a line over it, `.set-line`).
struct SetAction: View {
    let title: LocalizedStringKey
    var hasLine = false
    let action: () -> Void

    init(_ title: LocalizedStringKey, hasLine: Bool = false, action: @escaping () -> Void) { (self.title, self.hasLine, self.action) = (title, hasLine, action) }

    var body: some View {
        Button(action: action) {
            Text(title).type(17).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).padding(.horizontal, 16).contentShape(Rectangle())
        }
        .buttonStyle(.setButton)
        .overlay(alignment: .top) { if hasLine { Palette.hair.frame(height: 0.5) } }
    }
}

/// Words that open what is under them (the web's `details`), with its triangle.
struct SetDetails<Content: View>: View {
    let title: LocalizedStringKey
    @Binding var isOpen: Bool
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) { (self.title, _isOpen, self.content) = (title, isOpen, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 7) {
                    Path { $0.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 4.5), CGPoint(x: 0, y: 9)]) }.fill().frame(width: 8, height: 9).rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title).type(14, line: 19.6)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.feltPlain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { content }
        }
        .foregroundStyle(Palette.barText)
    }
}

/// Words that are a button in the settings, fainter while pressed (`.set-link`, `.set-mini`, `.lang-back`).
struct SetButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        @Environment(\.accessibilityShowButtonShapes) private var showsShape
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.underline(showsShape).foregroundStyle(Palette.accentInk).opacity(configuration.isPressed ? 0.55 : isEnabled ? 1 : 0.5)
        }
    }
}

extension PrimitiveButtonStyle where Self == SetButtonStyle {
    static var setButton: SetButtonStyle { SetButtonStyle() }
}

/// A row that leads further, grey while pressed (`.set-nav`).
struct SetRowStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(configuration.isPressed ? Palette.spFill : .clear, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

extension PrimitiveButtonStyle where Self == SetRowStyle {
    static var setRow: SetRowStyle { SetRowStyle() }
}

/// The close button at the top of a full page (`.set-close`).
struct PageClose: View {
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(WebIcon.Bar.closePage, size: 14, line: 2.4).foregroundStyle(Palette.barSecondary).frame(width: 36, height: 36)
                .background(Palette.spFill, in: Circle()).contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(label)
    }
}
