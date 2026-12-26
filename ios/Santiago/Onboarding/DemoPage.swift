import SwiftUI

/// The demo (`.ob-demo` in onboarding.css): its map with a card on top that says what the app tells you at that moment, under it the three
/// acts and a button. A finger on the picture, or on the button at its right edge, plays it twice as fast; with Reduce Motion each press of the
/// button shows the next act as a still picture.
struct DemoPage: View {
    let player: DemoPlayer
    /// The phone's own rooms above and below.
    let safe: EdgeInsets
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DemoMapView(player: player)
                Color.clear.contentShape(Rectangle()).gesture(holds).accessibilityHidden(true)
                DemoCardView(card: player.card, isShown: !player.planVisible).padding(EdgeInsets(top: safe.top + 12, leading: 12, bottom: 0, trailing: 12))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                if !player.reduceMotion, !player.finished {
                    HoldButton(player: player, hold: hold).gesture(holds).padding(.trailing, 10).frame(maxWidth: .infinity, alignment: .trailing)
                        .opacity(player.planVisible ? 0 : 1)
                        .animation(still ? nil : .easeInOut(duration: 0.4), value: player.planVisible)
                }
                if player.planVisible {
                    DemoPlan(failed: player.failed, safe: safe).transition(still ? .identity : .opacity.animation(.easeInOut(duration: 0.8)))
                }
            }
            .clipped()
            TourActions(safe: safe, top: 12) {
                HStack(spacing: 6) {
                    act(1, "Walk to the stop")
                    act(2, "Tram 9")
                    act(3, "Walk to the station")
                }
                .padding(.bottom, 6)
                .accessibilityHidden(true)
                if player.finished { TourButton("Continue", action: done) } else if player.reduceMotion {
                    TourButton("Next", .soft) { player.next() }
                } else { TourButton("Skip the demo", .soft, action: done) }
            }
        }
        .background(Palette.spBg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("The demo: a walk, a tram ride and a walk in Bern"))
        .haptic(.lift, trigger: player.holding) { $1 }
        .onChange(of: player.finished) { _, over in
            guard over else { return }
            AccessibilityNotification.Announcement(player.arrived ? String(localized: "You have arrived at the main station. Continue to the questions.")
                : String(localized: "The demo can’t be shown here. Continue to the questions.")).post()
        }
    }

    private var holds: some Gesture { DragGesture(minimumDistance: 0).onChanged { _ in hold(true) }.onEnded { _ in hold(false) } }

    private func hold(_ on: Bool) {
        let on = on && !player.reduceMotion && !player.planVisible && !player.finished
        if player.holding != on { player.holding = on }
    }

    /// Where the journey is (`.ob-acts`).
    private func act(_ i: Int, _ name: LocalizedStringKey) -> some View {
        let isNow = player.act == i
        return Text(name).type(12, isNow ? 600 : 400, line: 14.4).foregroundStyle(isNow ? Palette.barText : Palette.obDim).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .overlay(alignment: .top) { Rectangle().fill(player.act < i ? Palette.spFill : scheme == .dark ? Palette.accentInk : Palette.userBlue).frame(height: 3) }
            .animation(still ? nil : .easeInOut(duration: 0.4), value: player.act)
    }
}

/// `.ob-fast`
private struct HoldButton: View {
    let player: DemoPlayer
    let hold: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 1) {
            Icon(WebIcon.Tour.fast, size: 26)
            Group { if player.holding { Text(verbatim: "2×").type(13, 700, line: 14.3) } else { Text("Hold").type(12, 900, line: 13.2) } }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minWidth: 58, minHeight: 68)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .circular)
            WebSurface(color: .clear, shape: shape, shadow: Self.shadow)
            shape.fill(player.holding ? Palette.you : DemoLook.ink.opacity(0.62))
        }
        .scaleEffect(player.holding ? 1.08 : 1)
        .animation(still ? nil : WebCurve.spring.animation(0.2), value: player.holding)
        .accessibilityElement()
        .accessibilityLabel(Text("Hold to play twice as fast"))
        .accessibilityAddTraits(player.holding ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { hold(!player.holding) } // (VoiceOver cannot hold: a double tap switches it)
    }

    private static let shadow = WebShadow(light: ring, dark: ring), ring: [WebShadow.Layer] = [.init(x: 0, y: 0, blur: 0, spread: 1.5, color: 0xFFFFFF, opacity: 0.55)]
}

/// What the app says at a moment of the journey (`.ob-card`): dark by day, light at night.
private struct DemoCardView: View {
    let card: DemoCard
    /// (else the trip at a glance lies over it)
    let isShown: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let c = content
        HStack(spacing: 11) {
            Icon(c.icon, size: 23, line: 2).foregroundStyle(.white).frame(width: 40, height: 40)
                .background { Circle().animation(still ? nil : .easeInOut(duration: 0.45)) { $0.foregroundStyle(c.color) } } // (its colour only: the card changes its height at once)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: c.title).type(15.5, 700, line: 18.6, tracking: -0.155)
                Text(verbatim: c.note).type(13, line: 16.25).opacity(0.8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(scheme == .dark ? DemoLook.ink : .white)
        .padding(EdgeInsets(top: 9, leading: 9, bottom: 9, trailing: 14))
        .surface(scheme == .dark ? Color(hex: 0xF2F3F5) : DemoLook.ink, in: RoundedRectangle(cornerRadius: 20, style: .circular), shadow: Self.shadow)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityHidden(!isShown)
        .onChange(of: isShown ? card : nil, initial: true) { _, now in
            if now != nil { AccessibilityNotification.Announcement("\(content.title). \(content.note)").post() }
        }
    }

    private static let shadow = WebShadow(
        light: [.init(x: 0, y: 8, blur: 24, spread: 0, color: 0, opacity: 0.28), .init(x: 0, y: 0, blur: 0, spread: 1.5, color: 0xFFFFFF, opacity: 0.92)],
        dark: [.init(x: 0, y: 8, blur: 24, spread: 0, color: 0, opacity: 0.45), .init(x: 0, y: 0, blur: 0, spread: 1.5, color: 0x0B0D10, opacity: 1)])

    private var content: (icon: WebIcon, color: Color, title: String, note: String) {
        typealias I = WebIcon.Tour
        return switch card {
        case .walkToTram: (I.walk, Palette.you, String(localized: "Walk to tram platform B"), String(localized: "Across Hirschengraben, 40 m. Tram 9 comes in 1 min"))
        case .waiting: (I.wait, Palette.obRail, String(localized: "Waiting for tram 9"), String(localized: "Bern, Hirschengraben, platform B"))
        case .onTram: (I.tram, DemoLook.tram, String(localized: "You’re on tram 9"), String(localized: "The app noticed that you got on. Next stop: Bern, Bahnhof"))
        case .getOff: (I.off, Palette.you, String(localized: "Bern, Bahnhof: get off here"), String(localized: "Then a short walk to the main entrance of the station"))
        case .walkToStation: (I.walk, Palette.you, String(localized: "Walk to the main entrance"), String(localized: "Across Bahnhofplatz and under the Baldachin, 100 m"))
        case .arrived: (I.off, Palette.you, String(localized: "You have arrived"), String(localized: "Bern main station, main entrance"))
        }
    }
}

/// The trip at a glance (`.ob-plan`), over the map until it is there and long enough to be read: its legs come in one after the other. If the
/// map does not come, it stays.
private struct DemoPlan: View {
    let failed: Bool
    let safe: EdgeInsets
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @State private var isIn = false

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your trip").textCase(.uppercase).type(13, tracking: 0.26).foregroundStyle(Palette.obDim).padding(.bottom, 6).modifier(rise(1, 0))
                    BalancedLines { Text("Hirschengraben to Bern main station").type(28, 700, line: 32.2, tracking: 0.28).foregroundStyle(Palette.barText) }
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 26).modifier(rise(1.1, 0.15))
                    leg(0, WebIcon.Tour.walk, "Walk to the tram", "Across Hirschengraben to platform B, 40 m")
                    leg(1, WebIcon.Tour.tram, "Tram 9", "One stop to Bern, Bahnhof")
                    leg(2, WebIcon.Tour.walk, "Walk to the station", "Under the Baldachin to the main entrance, 100 m")
                    if failed {
                        Text("The map for the demo could not be loaded.").type(15, line: 20.25).foregroundStyle(Palette.obDim).padding(.top, 30)
                    } else {
                        Capsule(style: .circular).fill(Palette.spFill).frame(height: 4)
                            .overlay(alignment: .leading) {
                                Capsule(style: .circular).fill(scheme == .dark ? Palette.accentInk : Palette.userBlue).scaleEffect(x: isIn || still ? 1 : 0, anchor: .leading)
                                    .animation(still ? nil : WebCurve(0.3, 0.1, 0.3, 1).animation(4.2), value: isIn)
                            }
                            .clipShape(Capsule(style: .circular))
                            .padding(.top, 34)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: 552, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .background(Palette.spBg)
        .onAppear { isIn = true }
    }

    private func rise(_ duration: Double, _ delay: Double) -> Rise { Rise(isIn: isIn || still, by: 16, still ? nil : WebCurve.spring.animation(duration).delay(delay)) }

    private func leg(_ i: Int, _ icon: WebIcon, _ title: LocalizedStringKey, _ note: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Icon(icon, size: 25, line: 2).foregroundStyle(.white).frame(width: 46, height: 46).background(i == 1 ? DemoLook.tram : Palette.userBlue, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).type(18, 600, line: 21.6).foregroundStyle(Palette.barText)
                Text(note).type(15, line: 19.5).foregroundStyle(Palette.obDim)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, i < 2 ? 26 : 0)
        .overlay(alignment: .topLeading) {
            if i < 2 { // (the line that joins it to the next grows down from it)
                RoundedRectangle(cornerRadius: 2, style: .circular).fill(Palette.spFill).frame(width: 4).padding(EdgeInsets(top: 46, leading: 21, bottom: 2, trailing: 0))
                    .scaleEffect(y: isIn || still ? 1 : 0, anchor: .top)
                    .animation(still ? nil : .easeInOut(duration: 0.9).delay(1.2 + 0.8 * Double(i)), value: isIn)
            }
        }
        .accessibilityElement(children: .combine)
        .modifier(rise(1.1, 0.7 + 0.8 * Double(i)))
    }
}

/// Fades in on its way up.
struct Rise: ViewModifier {
    let isIn: Bool, way: CGFloat, animation: Animation?

    init(isIn: Bool, by way: CGFloat, _ animation: Animation?) { (self.isIn, self.way, self.animation) = (isIn, way, animation) }

    func body(content: Content) -> some View { content.opacity(isIn ? 1 : 0).offset(y: isIn ? 0 : way).animation(animation, value: isIn) }
}
