import SwiftUI

/// The introduction for a first visit: a welcome page, a short demo of a journey, then two questions that set existing settings
/// (walking speed, access needs), then the map. Nothing is kept here: every answer goes straight into the settings
/// (src/onboarding.ts, docs/onboarding.md). It is a full-screen cover; `app.showOnboarding` closes it.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Page { case welcome, demo, speed, access }
    /// Where the tour opens (scenes for pictures start further on).
    static var firstPage = Page.welcome

    @State private var page = Self.firstPage
    @State private var player = DemoPlayer()

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            switch page {
            case .welcome: welcome.transition(.opacity)
            case .demo: demo.transition(.opacity)
            case .speed: speed.transition(.opacity)
            case .access: access.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: page)
        .interactiveDismissDisabled()
    }

    private func go(_ p: Page) { withAnimation { page = p } }

    // MARK: Welcome

    private var welcome: some View {
        pageLayout {
            WelcomeArt().frame(height: 190).padding(.bottom, 8)
            Text("Want to see what the app can do for you?").font(.largeTitle.bold()).foregroundStyle(Palette.accentInk)
            Text("Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute.")
                .font(.title3).foregroundStyle(.secondary)
        } actions: {
            primary("Yes, show me") { player.reduceMotion = reduceMotion; go(.demo) }
            quiet("Skip demo") { go(.speed) }
        }
    }

    // MARK: Demo

    private var demo: some View {
        VStack(spacing: 0) {
            OnboardingDemoView(player: player)
                .accessibilityLabel("The demo: a walk, a tram ride and a walk in Bern")
            VStack(spacing: 14) {
                actDots
                if player.finished {
                    primary("Continue") { go(.speed) }
                } else {
                    Button { if !player.next() { go(.speed) } } label: {
                        Text(reduceMotion ? "Next" : "Skip the demo").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            .background(.bar)
        }
        .ignoresSafeArea(edges: .top)
        .onAppear { player.reduceMotion = reduceMotion }
    }

    private var actDots: some View {
        let act = player.frame.act
        return HStack(spacing: 8) {
            ForEach(Array(["Walk to the stop", "Tram 9", "Walk to the station"].enumerated()), id: \.offset) { i, label in
                Text(LocalizedStringKey(label))
                    .font(.caption.weight(act == i + 1 ? .bold : .regular))
                    .foregroundStyle(act == i + 1 ? Palette.accentInk : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(act == i + 1 ? Palette.accent.opacity(0.14) : .clear, in: Capsule())
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Question 1: walking speed

    private var speed: some View {
        pageLayout {
            Text("Question 1 of 2").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk)
            Text("How fast do you walk?").font(.largeTitle.bold())
            Text("Used for every walk. Not sure? Leave it on Normal.").font(.title3).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(Settings.speedPresets.enumerated()), id: \.offset) { i, preset in
                    Button { store.settings.walkKmh = preset.kmh } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(preset.label)).font(.body.weight(.semibold))
                                Text(SpeedSlider.notes[i]).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(preset.kmh.formatted()) km/h").font(.subheadline).foregroundStyle(.secondary)
                            Image(systemName: selected(preset.kmh) ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected(preset.kmh) ? Palette.accent : Color(.systemGray3))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected(preset.kmh) ? .isSelected : [])
                    if i < Settings.speedPresets.count - 1 { Divider().padding(.leading, 16) }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Toggle(isOn: Binding(get: { store.settings.autoSpeed }, set: { store.settings.autoSpeed = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Adjust to how I walk")
                    Text("Measures your pace and sets the speed for you. Stays on this device.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } actions: {
            primary("Continue") { go(.access) }
            quiet("Back") { go(.welcome) }
        }
    }

    private func selected(_ kmh: Double) -> Bool { Settings.nearestPreset(store.settings.walkKmh).kmh == kmh }

    // MARK: Question 2: access needs

    private struct Need: Identifiable {
        let id: String
        let symbol: String
        let color: MapColor
        let title: LocalizedStringKey
        let note: LocalizedStringKey?
        let keyPath: WritableKeyPath<Settings, Bool>
        let impliedBy: ((Settings) -> Bool)?
    }

    private static let needs: [Need] = [
        .init(id: "wheelchair", symbol: "figure.roll", color: .navy, title: "I use a wheelchair",
              note: "Step-free routes that also avoid barriers a wheelchair can’t pass.", keyPath: \.wheelchair, impliedBy: nil),
        .init(id: "stepFree", symbol: "stairs", color: .sun, title: "I can’t take stairs or escalators",
              note: "For example with a pushchair, a walking aid or heavy luggage.", keyPath: \.stepFree, impliedBy: { $0.wheelchair }),
        .init(id: "fewerStairs", symbol: "figure.stairs", color: .tang, title: "Stairs are hard for me",
              note: "Takes a lift or ramp when the detour is small.", keyPath: \.fewerStairs, impliedBy: { $0.stepFree }),
        .init(id: "noEscalators", symbol: "arrow.up.right", color: .rose, title: "I avoid escalators", note: nil,
              keyPath: \.noEscalators, impliedBy: { $0.stepFree }),
        .init(id: "lowVision", symbol: "eye.fill", color: .rose, title: "I’m blind or have low vision",
              note: "Events and groups for you, with the Community events add-on. Doesn’t change routes yet.", keyPath: \.lowVision, impliedBy: nil),
    ]

    private var access: some View {
        pageLayout {
            Text("Question 2 of 2").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk)
            Text("Is there anything the app should plan around?").font(.largeTitle.bold())
            Text("Switch on what applies to you.").font(.title3).foregroundStyle(.secondary)
            let eff = store.settings.effective
            VStack(spacing: 0) {
                ForEach(Array(Self.needs.enumerated()), id: \.element.id) { i, need in
                    let implied = need.impliedBy?(eff) ?? false
                    Toggle(isOn: Binding(get: { implied || store.settings[keyPath: need.keyPath] }, set: { store.settings[keyPath: need.keyPath] = $0 })) {
                        SettingLabel(title: need.title, note: need.note, symbol: need.symbol, color: need.color)
                    }
                    .disabled(implied)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    if i < Self.needs.count - 1 { Divider().padding(.leading, 58) }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Stays on this device. Change it anytime in Settings.").font(.footnote).foregroundStyle(.secondary)
            if location.authorization == .notDetermined {
                Text("Next, your phone asks for your location, to show where you are and start journeys there.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } actions: {
            primary("Open the map") {
                app.showOnboarding = false
                location.start() // the location prompt comes only now
            }
            quiet("Back") { go(.speed) }
        }
    }

    // MARK: Layout

    private func pageLayout<Content: View, Actions: View>(@ViewBuilder _ content: () -> Content, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content() }
                    .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 16)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
            }
            VStack(spacing: 8) { actions() }
                .padding(.horizontal, 24).padding(.vertical, 12)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }

    private func quiet(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity).padding(.vertical, 6) }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.accentInk)
    }
}

/// The welcome picture: a street map with a walk (sun), a tram (rose) and the pin (tang).
private struct WelcomeArt: View {
    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 340, sy = size.height / 190
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            let block = Color(.secondarySystemFill)
            for r in [CGRect(x: 0, y: 0, width: 118, height: 52), CGRect(x: 150, y: 0, width: 190, height: 38),
                      CGRect(x: 0, y: 118, width: 62, height: 72), CGRect(x: 214, y: 142, width: 126, height: 48)] {
                ctx.fill(Path(roundedRect: CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy), cornerRadius: 10), with: .color(block))
            }
            var walk = Path(); walk.move(to: p(62, 150)); walk.addCurve(to: p(150, 118), control1: p(84, 112), control2: p(118, 108))
            var walk2 = Path(); walk2.move(to: p(234, 96)); walk2.addCurve(to: p(280, 48), control1: p(256, 70), control2: p(260, 56))
            var tram = Path(); tram.move(to: p(150, 118)); tram.addCurve(to: p(234, 96), control1: p(182, 128), control2: p(212, 122))
            for w in [walk, walk2] {
                ctx.stroke(w, with: .color(Color(hex: 0x14161A)), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                ctx.stroke(w, with: .color(Palette.walk), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            }
            ctx.stroke(tram, with: .color(.white), style: StrokeStyle(lineWidth: 12, lineCap: .round))
            ctx.stroke(tram, with: .color(Palette.rose), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            for c in [p(150, 118), p(234, 96)] {
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.white))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(Palette.navy), lineWidth: 3.5)
            }
            let pin = p(280, 48)
            ctx.fill(Path(ellipseIn: CGRect(x: pin.x - 9, y: pin.y - 9, width: 18, height: 18)), with: .color(Palette.pin))
            let you = p(62, 150)
            ctx.fill(Path(ellipseIn: CGRect(x: you.x - 9, y: you.y - 9, width: 18, height: 18)), with: .color(Palette.accent))
            ctx.stroke(Path(ellipseIn: CGRect(x: you.x - 9, y: you.y - 9, width: 18, height: 18)), with: .color(.white), lineWidth: 3)
        }
        .accessibilityHidden(true)
    }
}
