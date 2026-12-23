import SwiftUI

/// The tour, from Settings: a welcome over Bern, the demo of a journey, then two questions that set existing settings (walking
/// speed, access needs), then the map. Nothing is kept here: every answer goes straight into the settings
/// (src/onboarding.ts, docs/onboarding.md). A full-screen cover; `app.showOnboarding` closes it.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Page { case welcome, demo, speed, access }
    /// Where the tour opens (scenes for pictures start further on).
    static var firstPage = Page.welcome

    @State private var page = Self.firstPage
    @State private var player = DemoPlayer()

    var body: some View {
        ZStack {
            if page == .welcome || page == .demo {
                // one map for both: it is there when the demo starts
                DemoMapView(player: player, reduceMotion: reduceMotion).ignoresSafeArea().transition(.opacity)
            }
            switch page {
            case .welcome: welcome.transition(.opacity)
            case .demo: DemoPage(player: player) { go(.speed) }.transition(.opacity)
            case .speed: speed.transition(turn)
            case .access: access.transition(turn)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .interactiveDismissDisabled()
        .onAppear { if page == .demo { player.start(reduceMotion: reduceMotion) } }
    }

    private var turn: AnyTransition { reduceMotion ? .opacity : .push(from: .trailing) }

    private func go(_ next: Page) {
        withAnimation(.smooth(duration: 0.45)) { page = next }
        if next == .demo { player.start(reduceMotion: reduceMotion) } else { player.stop() }
    }

    private func close() {
        app.showOnboarding = false
        // where the position was never asked for, the map's card does it now
        if location.authorization == .notDetermined { app.askingLocation = true }
    }

    // MARK: Welcome

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ViewThatFits(in: .vertical) {
                welcomeWords
                ScrollView { welcomeWords }
            }
            VStack(spacing: 10) {
                TourButton("Yes, show me") { go(.demo) }
                TourButton("Skip demo", quiet: true) { go(.speed) }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)
        }
        .background {
            // the map goes over into the page
            // (large text begins higher up)
            let up = typeSize.isAccessibilitySize ? 0.3 : 0
            LinearGradient(stops: [.init(color: .clear, location: max(0, 0.28 - up)), .init(color: Color(.systemBackground).opacity(0.97), location: 0.57 - up),
                                   .init(color: Color(.systemBackground), location: 0.66 - up)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) { closeButton }
    }

    private var welcomeWords: some View {
        VStack(spacing: 12) {
            Text("Want to see what the app can do for you?").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text("Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute.")
                .font(.title3).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 480)
        .padding(.horizontal, 28)
    }

    private var closeButton: some View {
        Button { close() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 28, height: 28) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(.primary)
            .padding(.trailing, 16).padding(.top, 4)
            .accessibilityLabel("Close the tour")
    }

    // MARK: Question 1: walking speed

    private var speed: some View {
        question(1, "figure.walk", "How fast do you walk?", "Used for every walk. Not sure? Leave it on Normal.") {
            Section {
                ForEach(Array(Settings.speedPresets.enumerated()), id: \.offset) { i, preset in
                    let on = Settings.nearestPreset(store.settings.walkKmh).kmh == preset.kmh
                    Button { withAnimation(.snappy(duration: 0.2)) { store.settings.walkKmh = preset.kmh } } label: {
                        let pace = Text(verbatim: "\(preset.kmh.formatted(.number.locale(AppText.locale))) km/h").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(preset.label)).font(.body.weight(.semibold))
                                Text(SpeedSlider.notes[i]).font(.subheadline).foregroundStyle(.secondary)
                                if typeSize.isAccessibilitySize { pace }
                            }
                            Spacer(minLength: 8)
                            if !typeSize.isAccessibilitySize { pace }
                            Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.accentInk).opacity(on ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Section {
                @Bindable var store = store
                SettingToggle(title: "Adjust to how I walk", note: "Measures your pace and sets the speed for you. Stays on this device.",
                              symbol: "figure.walk.motion", isOn: $store.settings.autoSpeed)
            }
        } actions: {
            TourButton("Continue") { go(.access) }
        } back: { go(.welcome) }
            .sensoryFeedback(.selection, trigger: store.settings.walkKmh)
    }

    // MARK: Question 2: access needs

    private var access: some View {
        question(2, "figure.roll", "Is there anything the app should plan around?", "Switch on what applies to you.") {
            Section {
                need("I use a wheelchair", "Step-free routes that also avoid barriers a wheelchair can’t pass.", "figure.roll", .navy, \.wheelchair)
                need("I can’t take stairs or escalators", "For example with a pushchair, a walking aid or heavy luggage.", "stairs", .sun, \.stepFree, \.wheelchair)
                need("Stairs are hard for me", "Takes a lift or ramp when the detour is small.", "figure.stairs", .tang, \.fewerStairs, \.stepFree)
                need("I avoid escalators", nil, "arrow.up.right", .rose, \.noEscalators, \.stepFree)
                need("I’m blind or have low vision", "Events and groups for you, with the Community events add-on. Doesn’t change routes yet.", "eye.fill", .navy, \.lowVision)
            } footer: { Text("Stays on this device. Change it anytime in Settings.") }
        } actions: {
            TourButton("Open the map") { close() }
        } back: { go(.speed) }
            .sensoryFeedback(.selection, trigger: store.settings)
    }

    /// A need; one that a stricter need includes is on and cannot be switched off.
    private func need(_ title: LocalizedStringKey, _ note: LocalizedStringKey?, _ symbol: String, _ color: MapColor,
                      _ key: WritableKeyPath<Settings, Bool>, _ includedIn: KeyPath<Settings, Bool>? = nil) -> some View {
        let included = includedIn.map { store.settings.effective[keyPath: $0] } ?? false
        return SettingToggle(title: title, note: note, symbol: symbol, color: color,
                             isOn: Binding(get: { included || store.settings[keyPath: key] }, set: { on in withAnimation { store.settings[keyPath: key] = on } }))
            .disabled(included)
    }

    // MARK: Layout

    private func question<Content: View, Actions: View>(
        _ number: Int, _ symbol: String, _ title: LocalizedStringKey, _ note: LocalizedStringKey,
        @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions, back: @escaping () -> Void) -> some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: symbol).font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 72, height: 72).background(Palette.navy.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityHidden(true)
                    Text("Question \(number) of 2").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk).padding(.top, 6)
                    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(note).font(.title3).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 4, trailing: 8))
            }
            content()
        }
        .contentMargins(.top, 56, for: .scrollContent)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaBar(edge: .bottom, spacing: 0) { // (what scrolls under the button fades out)
            actions().frame(maxWidth: 480).padding(.horizontal, 24).padding(.vertical, 12)
        }
        .overlay(alignment: .topLeading) {
            Button(action: back) { Image(systemName: "chevron.backward").font(.system(size: 17, weight: .semibold)).frame(width: 28, height: 28) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .tint(.primary)
                .padding(.leading, 16).padding(.top, 4)
                .accessibilityLabel("Back")
        }
        .overlay(alignment: .topTrailing) { closeButton }
    }
}

/// The tour's wide buttons: filled for the way on, plain glass for the other.
struct TourButton: View {
    let title: LocalizedStringKey
    var quiet = false
    let action: () -> Void

    init(_ title: LocalizedStringKey, quiet: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.quiet = quiet
        self.action = action
    }

    var body: some View {
        if quiet {
            Button(action: action) { label }.buttonStyle(.glass).tint(Palette.accentInk).controlSize(.large)
        } else {
            Button(action: action) { label }.buttonStyle(.glassProminent).tint(Palette.accent).controlSize(.large)
        }
    }

    private var label: some View { Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 30) }
}
