import SwiftUI

// The rows of the web's settings and add-ons (`.set-…` in index.html): groups of rows on `spCard`, with the page `spBg` behind.

/// A page behind a row of the settings (`.lang-page`): the way back stays at the top, the title goes with what is under it.
struct SetPage<Top: View, Content: View>: View {
    let title: Text
    /// The page it goes back to.
    let back: Text
    /// The small print under the title (`.lang-note`).
    let note: Text?
    /// Scrolls up to the way back and stays under it (the search of the languages); with it only the rows in sight are made.
    @ViewBuilder let top: Top
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: Text, back: Text = Text("Settings"), note: Text? = nil, @ViewBuilder top: () -> Top, @ViewBuilder content: () -> Content) {
        (self.title, self.back, self.note, self.top, self.content) = (title, back, note, top(), content())
    }

    var body: some View {
        ScrollView {
            Group {
                if Top.self == EmptyView.self { VStack(alignment: .leading, spacing: 0) { head; content } } else {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) { head; Section { content } header: { top } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            Button { dismiss() } label: {
                HStack(spacing: 2) { Icon(WebIcon.Bar.back, size: 24, line: 2.6); back.type(17) }
                    .padding(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 10)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.setButton)
            .accessibilityLabel(Text("Back"))
            .accessibilityHint(back)
            .padding(.leading, -10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
            .background(Palette.spBg.ignoresSafeArea())
        }
        .background(Palette.spBg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar) // (the stack has `swipesBack`)
    }

    @ViewBuilder private var head: some View {
        title.type(34, 700, line: 37.4, tracking: 0.34).foregroundStyle(Palette.barText).fixedSize(horizontal: false, vertical: true)
            .padding(EdgeInsets(top: 4, leading: 0, bottom: 12, trailing: 0))
            .accessibilityAddTraits(.isHeader)
        if let note { SetFoot(note).padding(.top, -8).padding(.bottom, 16) }
    }
}

extension SetPage where Top == EmptyView {
    init(_ title: Text, back: Text = Text("Settings"), note: Text? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, back: back, note: note, top: { EmptyView() }, content: content)
    }
}

/// The search at the top of a page with a long list (`.lang-find`), for `SetPage`'s `top`.
struct SetFind: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState private var isTyping: Bool

    init(_ prompt: LocalizedStringKey, text: Binding<String>) { (self.prompt, _text) = (prompt, text) }

    var body: some View {
        TextField(text: $text, prompt: Text(prompt).foregroundStyle(Palette.barSecondary)) { Text(prompt) }
            .type(17).foregroundStyle(Palette.barText)
            .focused($isTyping)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            .padding(EdgeInsets(top: 0, leading: 38, bottom: 0, trailing: 12))
            .frame(minHeight: 44)
            .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 12, style: .circular))
            .overlay { if isTyping { RoundedRectangle(cornerRadius: 12, style: .circular).inset(by: -1).stroke(Palette.userBlue, lineWidth: 2) } }
            .overlay(alignment: .leading) { Icon(WebIcon.Bar.find, size: 18, line: 2.4).foregroundStyle(Palette.barSecondary).padding(.leading, 10) }
            .contentShape(Rectangle())
            .onTapGesture { isTyping = true }
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .background(Palette.spBg)
            .padding(.horizontal, -16)
    }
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
            title.textCase(.uppercase).type(13, line: 16, tracking: 0.26).foregroundStyle(Palette.barSecondary)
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

/// Words that open what is under them (the web's `details`), with the iPhone's own triangle: a line to tap, or small print that nobody else has
/// to know of (`details.set-foot`).
struct SetDetails<Content: View>: View {
    private let title: LocalizedStringKey, given: Binding<Bool>?, content: Content
    @State private var own = false

    init(_ title: LocalizedStringKey, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) { (self.title, given, self.content) = (title, isOpen, content()) }
    init(foot title: LocalizedStringKey, @ViewBuilder content: () -> Content) { (self.title, given, self.content) = (title, nil, content()) }

    var body: some View {
        let isFoot = given == nil, isOpen = given?.wrappedValue ?? own
        VStack(alignment: .leading, spacing: 0) {
            Button { if let given { given.wrappedValue.toggle() } else { own.toggle() } } label: {
                HStack(spacing: isFoot ? 5 : 7) {
                    Path { $0.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 4.5), CGPoint(x: 0, y: 9)]) }.fill().frame(width: 8, height: 9).rotationEffect(.degrees(isOpen ? 90 : 0))
                        .environment(\.layoutDirection, .leftToRight).flipsForRightToLeftLayoutDirection(true)
                    if isFoot { Text(title).type(13, line: 18.2) } else { Text(title).type(14, line: 19.6) }
                }
                .frame(minHeight: isFoot ? nil : 44).contentShape(Rectangle().inset(by: isFoot ? -13 : 0))
            }
            .buttonStyle(.feltPlain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { content }
        }
        .foregroundStyle(isFoot ? Palette.barSecondary : Palette.barText)
        .frame(maxWidth: isFoot ? .infinity : nil, alignment: .leading)
        .padding(isFoot ? EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16) : EdgeInsets())
    }
}

/// What stays private, behind its lock (`.set-private`): small print in the full colour of the words.
struct SetPrivate: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    @ScaledMetric(relativeTo: .body) private var unit = 1.0

    var body: some View {
        // (the first line leaves room for the lock, the next go on under it)
        Text("\(Text(verbatim: "\u{2003}\u{2004}\u{200A}"))\(Text(text))").type(13, line: 18.2).foregroundStyle(Palette.barText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) { Icon(WebIcon.Settings.lock, size: 13 * unit, line: 2.2).foregroundStyle(Palette.barText).padding(.top, 2 * unit) }
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
    }
}

/// The card a group's rows are on (`.set-group`).
struct SetGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }.padding(.vertical, 4).frame(maxWidth: .infinity)
            .background(Palette.spCard, in: RoundedRectangle(cornerRadius: 20, style: .circular))
    }
}

/// A card with words to be read, a paragraph each.
struct SetProse<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }.type(15, line: 21).foregroundStyle(Palette.barText).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .background(Palette.spCard, in: RoundedRectangle(cornerRadius: 20, style: .circular))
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
    @Environment(\.dimsSwitchRow) private var dimsRow
    @Environment(\.isEnabled) private var isEnabled

    init(_ icon: WebIcon?, _ title: Text, note: Text? = nil, isOn: Binding<Bool>) { (self.icon, self.title, self.note, _isOn) = (icon, title, note, isOn) }

    var body: some View {
        Button { if !TouchWatch.isSwipe { isOn.toggle() } } label: {
            SetRow(icon, title, note: note) { SwitchKnob(isOn: isOn) }
        }
        .buttonStyle(SwitchPress())
        .haptic(trigger: isOn) { _, on in .toggle(on) }
        .accessibilityRepresentation { Toggle(isOn: $isOn) { title; if let note { note } } }
        .opacity(dimsRow && !isEnabled ? 0.5 : 1)
    }
}

/// The web's switch (`.switch`), for a `Toggle` that stands elsewhere.
struct WebSwitch: ToggleStyle {
    /// Without its label, which stands beside it.
    var isAlone = false
    /// How large it is (`zoom`).
    var zoom: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        Button { if !TouchWatch.isSwipe { configuration.isOn.toggle() } } label: {
            HStack(spacing: 14) {
                if !isAlone { configuration.label.frame(maxWidth: .infinity, alignment: .leading) }
                SwitchKnob(isOn: configuration.isOn).scaleEffect(zoom).frame(width: 51 * zoom, height: 31 * zoom)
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
    /// A switch that cannot be turned dims its whole row, not only itself (`.ob .set-row`).
    @Entry var dimsSwitchRow = false
}

private struct SwitchKnob: View {
    let isOn: Bool
    @Environment(\.isSwitchPressed) private var isPressed
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dimsSwitchRow) private var dimsRow
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Capsule(style: .circular).fill(isOn ? Palette.userBlue : Palette.spOff)
            .frame(width: 51, height: 31)
            .overlay(alignment: .leading) {
                Capsule(style: .circular).knob().frame(width: isPressed ? 33 : 27, height: 27).offset(x: isOn ? (isPressed ? 16 : 22) : 2)
            }
            .animation(still ? nil : WebCurve.spring.animation(0.3), value: isOn)
            .animation(still ? nil : .easeInOut(duration: 0.2), value: isPressed)
            .opacity(isEnabled || dimsRow ? 1 : 0.5)
    }
}

extension View {
    /// Its switches, where they cannot be turned, dim their whole row.
    func switchDimsRow() -> some View { environment(\.dimsSwitchRow, true) }
}

private extension Shape {
    func knob() -> some View { fill(.white.shadow(.drop(color: .black.opacity(0.15), radius: 4, y: 3)).shadow(.drop(color: .black.opacity(0.16), radius: 0.5, y: 1))) }
}

/// A row that leads further (`.set-nav`), for a `Button` with `.buttonStyle(.setRow)`: what is chosen there goes under its words where the two
/// do not fit side by side.
struct SetNav: View {
    let icon: WebIcon, title: Text
    var value: Text?

    init(_ icon: WebIcon, _ title: Text, value: Text? = nil) { (self.icon, self.title, self.value) = (icon, title, value) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                IconTile(icon: icon)
                words.fixedSize()
                Spacer(minLength: 0)
                if let value { SetValue(value).fixedSize() }
                SetChevron()
            }
            HStack(spacing: 14) {
                IconTile(icon: icon)
                VStack(alignment: .leading, spacing: 4) { words; if let value { SetValue(value) } }.frame(maxWidth: .infinity, alignment: .leading)
                SetChevron()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var words: some View { title.type(17, line: 21.25).foregroundStyle(Palette.barText) }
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

/// A row whose choice is made from a menu (`.set-choice`): beside its words where both fit whole, else on a line of its own under them.
struct SetChoice<Value: Hashable>: View {
    let icon: WebIcon
    let title: Text
    @Binding var value: Value
    let choices: [(value: Value, title: Text)]

    init(_ icon: WebIcon, _ title: Text, value: Binding<Value>, choices: [(value: Value, title: Text)]) { (self.icon, self.title, _value, self.choices) = (icon, title, value, choices) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { words.fixedSize(); Spacer(minLength: 0); select.fixedSize() }
            VStack(alignment: .trailing, spacing: 6) { words.frame(maxWidth: .infinity, alignment: .leading); select }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
    }

    private var words: some View {
        HStack(spacing: 14) { IconTile(icon: icon); title.type(17, line: 21.25).foregroundStyle(Palette.barText) }.accessibilityHidden(true)
    }
    private var select: some View { SetSelect(label: title, value: $value, choices: choices) }
}

/// One of a few, chosen from a menu, as the iPhone draws the web's `select`: as wide as its longest choice.
struct SetSelect<Value: Hashable>: View {
    let label: Text
    @Binding var value: Value
    let choices: [(value: Value, title: Text)]

    private var chosen: Text { choices.first { $0.value == value }?.title ?? Text(verbatim: "") }

    var body: some View {
        Menu {
            Picker(selection: $value) { ForEach(choices, id: \.value) { $0.title.tag($0.value) } } label: { label }
        } label: {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    ForEach(choices, id: \.value) { $0.title.hidden() }
                    chosen
                }
                .type(16).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.web(12, 600)).frame(width: 10)
            }
            .foregroundStyle(Palette.barText)
            .padding(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 9))
            .frame(minHeight: 32)
            .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 6, style: .circular))
            .contentShape(Rectangle().inset(by: -6))
        }
        .haptic(.select, trigger: value)
        .accessibilityLabel(label)
        .accessibilityValue(chosen)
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
        .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 10, style: .circular))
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
                configuration.label.opacity(isEnabled ? 1 : 0.3).background(configuration.isPressed ? Palette.spFill : .clear, in: RoundedRectangle(cornerRadius: 10, style: .circular))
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
    @GestureState private var hasFinger = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    private let height: CGFloat = 31

    var body: some View {
        GeometryReader { g in
            let way = g.size.width - height, last = CGFloat(names.count - 1), at = drag ?? CGFloat(stop) / last
            ZStack(alignment: .leading) {
                Capsule(style: .circular).fill(Palette.spRail).frame(height: height)
                Capsule(style: .circular).fill(Palette.userBlue).frame(width: height + way * at, height: height)
                ForEach(names.indices, id: \.self) { i in
                    Circle().fill(.white).frame(width: 8, height: 8)
                        .overlay { if scheme == .light { Circle().inset(by: -0.75).stroke(Color(hex: 0x3C3C43, opacity: 0.35), lineWidth: 1.5) } }
                        .offset(x: height / 2 + way * CGFloat(i) / last - 4)
                }
                Circle().knob().frame(width: 27, height: 27).scaleEffect(drag == nil ? 1 : 1.08).offset(x: height / 2 + way * at - 13.5)
            }
            // (drawn from the left, and mirrored as a whole where one reads from the right; a finger is always measured from the left)
            .environment(\.layoutDirection, .leftToRight)
            .flipsForRightToLeftLayoutDirection(true)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($hasFinger) { _, on, _ in on = true }.onChanged { v in
                let x = direction == .rightToLeft ? g.size.width - v.location.x : v.location.x
                let to = min(1, max(0, (x - height / 2) / way)), isFirst = drag == nil, new = Int((to * last).rounded())
                withAnimation(isFirst && !still ? WebCurve.spring.animation(0.35) : nil) { drag = to }
                if isFirst || new != near { near = new; onNear(new) }
            }.onEnded { _ in rest() })
            // (the system took the finger away)
            .onChange(of: hasFinger) { _, on in if !on { rest() } }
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

    private func rest() {
        guard drag != nil else { return }
        withAnimation(still ? nil : WebCurve.spring.animation(0.35)) { (stop, drag) = (near, nil) }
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
        .setLine(hasLine)
    }
}

extension View {
    /// The line between it and what is over it in its group (`.set-line`).
    func setLine(_ isOn: Bool = true) -> some View { overlay(alignment: .top) { if isOn { Palette.hair.frame(height: 0.5) } } }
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
            configuration.label.background(configuration.isPressed ? Palette.spFill : .clear, in: RoundedRectangle(cornerRadius: 20, style: .circular))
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
