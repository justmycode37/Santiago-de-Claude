import SwiftUI

/// The tour, from Settings (src/onboarding.ts, onboarding.css): a welcome, the demo of a journey, then two questions that set existing
/// settings (walking speed, access needs), then the map. Nothing is kept here: every answer goes straight into the settings. A full-screen
/// cover; `app.showOnboarding` closes it.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still

    enum Page { case welcome, demo, speed, access }
    /// Where the tour opens (scenes for pictures start further on).
    static var firstPage = Page.welcome

    @State private var page = Self.firstPage
    @State private var player = DemoPlayer()
    @State private var choosingLanguage = false
    @State private var isLeaving = false

    var body: some View {
        GeometryReader { g in
            let safe = g.safeAreaInsets, isLow = g.size.height + safe.top + safe.bottom <= 760
            Group {
                switch page {
                case .welcome: welcome(safe, isLow)
                case .demo: DemoPage(player: player, safe: safe) { go(.speed) }
                case .speed: speed(safe, isLow)
                case .access: access(safe, isLow)
                }
            }
            .ignoresSafeArea()
        }
        .background(Palette.spBg.ignoresSafeArea())
        .opacity(isLeaving ? 0 : 1)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) { close() }
        .sheet(isPresented: $choosingLanguage) { NavigationStack { LanguageScreen(back: Text("Back")) } }
        .onAppear { if page == .demo { player.start(reduceMotion: still) } }
    }

    private func go(_ next: Page) {
        if next == .demo { player.start(reduceMotion: still) } else { player.stop() }
        page = next
    }

    /// It fades away over the map.
    private func close() {
        guard !isLeaving else { return }
        withAnimation(still ? nil : .easeInOut(duration: 0.35)) { isLeaving = true } completion: {
            var at = Transaction()
            at.disablesAnimations = true
            withTransaction(at) { app.showOnboarding = false }
            // where the position was never asked for, the map's card does it now
            if location.authorization == .notDetermined { app.askingLocation = true }
        }
    }

    // MARK: Welcome

    private func welcome(_ safe: EdgeInsets, _ isLow: Bool) -> some View {
        TourPage(safe: safe, isLow: isLow, isCentred: true) {
            TourDrawing().padding(.bottom, 28)
            TourTitle("Want to see what the app can do for you?")
            TourLead("Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute.", isLow: isLow)
            LanguageOfferLine { choosingLanguage = true }.padding(.horizontal, 16)
        } actions: {
            TourButton("Yes, show me") { go(.demo) }
            TourButton("Skip demo", .quiet) { go(.speed) }
        }
    }

    // MARK: Question 1: walking speed

    private static let paces: [LocalizedStringKey] = ["A careful pace, or with small children", "A stroll", "The pace timetables assume", "Walking with a purpose", "Almost a jog"]

    private func speed(_ safe: EdgeInsets, _ isLow: Bool) -> some View {
        @Bindable var store = store
        return TourPage(safe: safe, isLow: isLow) {
            TourStep(number: 1)
            TourTitle("How fast do you walk?")
            TourLead("Used for every walk. Not sure? Leave it on Normal.", isLow: isLow)
            SetGroup {
                ForEach(Array(Settings.speedPresets.enumerated()), id: \.offset) { i, preset in
                    let on = Settings.nearestPreset(store.settings.walkKmh).kmh == preset.kmh
                    Button { store.settings.walkKmh = preset.kmh } label: {
                        SetRow(nil, Text(LocalizedStringKey(preset.label)), note: Text(Self.paces[i]).foregroundStyle(Palette.obDim)) {
                            Text(verbatim: "\(preset.kmh.formatted(.number.locale(AppText.locale))) km/h").type(15).monospacedDigit().foregroundStyle(Palette.obDim)
                            TourPick(isOn: on)
                        }
                    }
                    .buttonStyle(.feltPlain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                }
            }
            SetGroup {
                SetSwitch(nil, Text("Adjust to how I walk"), note: Text("Measures your pace and sets the speed for you. Stays on this device.").foregroundStyle(Palette.obDim),
                          isOn: $store.settings.autoSpeed)
            }
            .padding(.top, 16)
        } actions: {
            TourButton("Continue") { go(.access) }
            TourButton("Back", .quiet) { go(.welcome) }
        }
    }

    // MARK: Question 2: access needs

    private func access(_ safe: EdgeInsets, _ isLow: Bool) -> some View {
        TourPage(safe: safe, isLow: isLow) {
            TourStep(number: 2)
            TourTitle("Is there anything the app should plan around?")
            TourLead("Switch on what applies to you.", isLow: isLow)
            SetGroup {
                need(WebIcon.Need.wheelchair, "I use a wheelchair", "Step-free routes that also avoid barriers a wheelchair can’t pass.", \.wheelchair)
                need(WebIcon.Need.stepFree, "I can’t take stairs or escalators", "For example with a pushchair, a walking aid or heavy luggage.", \.stepFree, \.wheelchair)
                need(WebIcon.Need.fewerStairs, "Stairs are hard for me", "Takes a lift or ramp when the detour is small.", \.fewerStairs, \.stepFree)
                need(WebIcon.Need.noEscalators, "I avoid escalators", nil, \.noEscalators, \.stepFree)
                need(WebIcon.Need.lowVision, "I’m blind or have low vision", "Events and groups for you, with the Community events add-on. Doesn’t change routes yet.", \.lowVision)
            }
            foot("Stays on this device. Change it anytime in Settings.")
            if location.authorization == .notDetermined { foot("Next, the app asks for your location, to show where you are and start journeys there.") }
        } actions: {
            TourButton("Open the map") { close() }
            TourButton("Back", .quiet) { go(.speed) }
        }
    }

    private func foot(_ text: LocalizedStringKey) -> some View { SetFoot(Text(text).foregroundStyle(Palette.obDim)).padding(.top, 4) }

    /// A need; one that a stricter need includes is on and cannot be switched off.
    private func need(_ icon: WebIcon, _ title: LocalizedStringKey, _ note: LocalizedStringKey?, _ key: WritableKeyPath<Settings, Bool>, _ includedIn: KeyPath<Settings, Bool>? = nil) -> some View {
        let included = includedIn.map { store.settings.effective[keyPath: $0] } ?? false
        return SetSwitch(icon, Text(title), note: note.map { Text($0).foregroundStyle(Palette.obDim) }, isOn: Binding(get: { included || store.settings[keyPath: key] }, set: { store.settings[keyPath: key] = $0 }))
            .disabled(included)
            .switchDimsRow()
    }
}

// MARK: Its parts

/// A page of the tour (`.ob-page`): what scrolls, and the buttons that stay at the bottom. It comes in from a little below.
private struct TourPage<Content: View, Actions: View>: View {
    let safe: EdgeInsets
    /// A low phone: the heading higher up, more of the list in sight.
    let isLow: Bool
    var isCentred = false
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var isIn = false
    /// More below: the list fades into the buttons until its end is in sight.
    @State private var fade: CGFloat = 0
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.bottom, isCentred ? 8 : 0)
                    .frame(maxWidth: 600, alignment: .leading)
                    .padding(EdgeInsets(top: top, leading: 16, bottom: 20, trailing: 16))
                    .frame(maxWidth: .infinity, minHeight: isCentred ? height : nil)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                let way = g.contentSize.height - g.containerSize.height
                return way < 1 ? 0 : 36 * min(1, max(0, (1 - g.contentOffset.y / way) / 0.1))
            } action: { fade = $1 }
            .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fade) } }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            TourActions(safe: safe) { actions }
        }
        .modifier(Rise(isIn: isIn || still, by: 14, still ? nil : WebCurve.spring.animation(0.45)))
        .onAppear { isIn = true }
    }

    private var top: CGFloat { safe.top + (isLow ? 16 : 28) }
}

/// The buttons at the foot of a page (`.ob-actions`).
struct TourActions<Content: View>: View {
    let safe: EdgeInsets
    var top: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) { content }.frame(maxWidth: 600).padding(EdgeInsets(top: top, leading: 16, bottom: safe.bottom + 18, trailing: 16)).frame(maxWidth: .infinity)
    }
}

/// `.ob-btn`: filled for the way on, words alone for the other, grey for what lets the demo go.
struct TourButton: View {
    enum Kind { case primary, quiet, soft }
    let title: LocalizedStringKey
    let kind: Kind
    let action: () -> Void

    init(_ title: LocalizedStringKey, _ kind: Kind = .primary, action: @escaping () -> Void) { (self.title, self.kind, self.action) = (title, kind, action) }

    var body: some View { Button(action: action) { Text(title) }.buttonStyle(Style(kind: kind)) }

    private struct Style: PrimitiveButtonStyle {
        let kind: Kind
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(kind: kind)) }
    }

    private struct Look: ButtonStyle {
        let kind: Kind
        @Environment(\.accessibilityShowButtonShapes) private var showsShape

        func makeBody(configuration: Configuration) -> some View {
            let isDown = configuration.isPressed
            configuration.label.type(17, kind == .quiet ? 400 : 600).multilineTextAlignment(.center).underline(showsShape && kind == .quiet)
                .foregroundStyle(kind == .primary ? .white : kind == .quiet ? Palette.accentInk : Palette.barText)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: kind == .quiet ? 48 : 52)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
                    switch kind {
                    case .primary: shape.fill(isDown ? Palette.userBlue.mix(with: .black, by: 0.18, in: .device) : Palette.userBlue)
                    case .soft: shape.fill(Palette.spFill)
                    case .quiet: EmptyView()
                    }
                }
                .contentShape(Rectangle())
                .opacity(!isDown || kind == .primary ? 1 : kind == .quiet ? 0.55 : 0.7)
        }
    }
}

/// `.ob-step`
private struct TourStep: View {
    let number: Int
    var body: some View {
        Text("Question \(number) of 2").textCase(.uppercase).type(13, line: 16, tracking: 0.26).foregroundStyle(Palette.obDim).padding(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
    }
}

private struct TourTitle: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        BalancedLines { Text(title).type(30, 700, line: 34.5, tracking: 0.3).foregroundStyle(Palette.barText) }.accessibilityAddTraits(.isHeader).padding(.horizontal, 16)
    }
}

/// `.ob-lead`
private struct TourLead: View {
    let text: LocalizedStringKey, isLow: Bool
    init(_ text: LocalizedStringKey, isLow: Bool) { (self.text, self.isLow) = (text, isLow) }

    var body: some View {
        Text(text).type(17, line: 23.8).foregroundStyle(Palette.obDim).fixedSize(horizontal: false, vertical: true)
            .padding(EdgeInsets(top: 12, leading: 16, bottom: isLow ? 18 : 22, trailing: 16))
    }
}

/// One of several, ticked (`.ob-pick`).
private struct TourPick: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Circle().fill(isOn ? Palette.userBlue : .clear).strokeBorder(isOn ? Palette.userBlue : Palette.obRail, lineWidth: 2).frame(width: 26, height: 26)
            .animation(still ? nil : .easeInOut(duration: 0.2), value: isOn)
            .overlay { if isOn { Icon(WebIcon.Tour.tick, size: 14, line: 2.4).foregroundStyle(.white) } }
            .padding(.trailing, 2)
    }
}

/// The drawing of the walk on the first page (`ART`, `.ob-art`).
private struct TourDrawing: View {
    private typealias Art = WebIcon.TourArt
    private static let width = Art.block.box.width, height = Art.block.box.height

    var body: some View {
        Canvas { all, size in
            all.scaleBy(x: size.width / Self.width, y: size.width / Self.width)
            func draw(_ icon: WebIcon, _ fill: Color? = nil, _ stroke: Color? = nil, _ width: CGFloat = 0, in c: GraphicsContext) {
                for part in icon.parts {
                    if let fill { c.fill(part.path, with: .color(fill)) }
                    if let stroke { c.stroke(part.path, with: .color(stroke), style: StrokeStyle(lineWidth: width, lineCap: icon.cap, lineJoin: .round)) }
                }
            }
            func word(_ text: String, x: CGFloat) -> (GraphicsContext) -> Void {
                { c in
                    let t = c.resolve(Text(verbatim: text).font(.web(17, 700)).foregroundStyle(.white))
                    let y: CGFloat = text == "B" ? 153 : 109, size = t.measure(in: CGSize(width: 100, height: 100))
                    c.draw(t, at: CGPoint(x: x, y: y - t.firstBaseline(in: size)), anchor: .top)
                }
            }
            draw(Art.block, Palette.obArt2, in: all)
            draw(Art.mon, Palette.tang, in: all)
            draw(Art.`case`, nil, DemoLook.ink, 21, in: all)
            draw(Art.way, nil, Palette.sun, 15, in: all)
            // (the tram's way ends flat at its stops)
            for part in Art.tram.parts { all.stroke(part.path, with: .color(DemoLook.tram), style: StrokeStyle(lineWidth: 15, lineCap: .butt, lineJoin: .round)) }
            var faint = all
            faint.opacity = 0.55
            draw(Art.chev, nil, DemoLook.ink, 3.2, in: faint)
            draw(Art.stop, .white, DemoLook.ink, 3.5, in: all)
            var turned = all
            turned.translateBy(x: 62, y: 150)
            turned.rotate(by: .degrees(32))
            turned.translateBy(x: -62, y: -150)
            draw(Art.you, Palette.you, .white, 3, in: turned)
            draw(Art.pin, Palette.rose, .white, 3, in: all)
            draw(Art.bay, Color(hex: 0x344D77), in: all)
            word("B", x: 149)(all)
            draw(Art.line, DemoLook.tram, .white, 2.5, in: all)
            word("9", x: 197)(all)
        }
        .aspectRatio(Self.width / Self.height, contentMode: .fit)
        .background(Palette.obArt)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .circular))
        .accessibilityHidden(true)
    }
}

/// `text-wrap: balance`: a heading as narrow as it can be without another line.
struct BalancedLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        return text.sizeThatFits(ProposedViewSize(width: width(proposal.width, text), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        text.place(at: bounds.origin, proposal: ProposedViewSize(width: width(proposal.width ?? bounds.width, text), height: nil))
    }

    private func width(_ full: CGFloat?, _ text: LayoutSubview) -> CGFloat? {
        guard let full, full.isFinite, full > 0 else { return full }
        func height(_ w: CGFloat) -> CGFloat { text.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }
        let least = height(full)
        guard least > height(.infinity) + 1 else { return full }
        var (low, high) = (full / 2, full)
        while high - low > 1 { let mid = (low + high) / 2; if height(mid) > least + 0.5 { low = mid } else { high = mid } }
        return high.rounded(.up)
    }
}
