import SwiftUI

/// The demo over its map (DemoMapView): a card on top with what the app tells you at that moment, the three acts and a button
/// below. A finger on the picture, or on the button at its right edge, plays it twice as fast; with Reduce Motion each press
/// of the button shows the next act as a still picture (docs/onboarding.md).
struct DemoPage: View {
    let player: DemoPlayer
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in hold(true) }.onEnded { _ in hold(false) })
                .accessibilityHidden(true)
            if player.planVisible {
                DemoPlan(failed: player.failed).transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    DemoCardView(card: player.card)
                        .padding(.horizontal, 16).padding(.top, 8)
                    Spacer()
                    if !player.reduceMotion, !player.finished { holdButton }
                }
                .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
        .animation(.easeOut(duration: 0.5), value: player.planVisible)
        .sensoryFeedback(.impact(weight: .light), trigger: player.holding) { _, now in now }
        .sensoryFeedback(.selection, trigger: player.act)
        .sensoryFeedback(.success, trigger: player.arrived) { _, now in now }
        .onChange(of: player.arrived) { _, here in
            if here { AccessibilityNotification.Announcement(String(localized: "You have arrived at the main station. Continue to the questions.")).post() }
        }
    }

    private func hold(_ on: Bool) {
        let on = on && !player.reduceMotion && !player.planVisible && !player.finished
        if player.holding != on { player.holding = on }
    }

    private var holdButton: some View {
        HStack {
            Spacer()
            VStack(spacing: 3) {
                Image(systemName: "forward.fill").font(.system(size: 17, weight: .semibold))
                Text("Hold").font(.caption2.weight(.semibold))
                Text(verbatim: "2×").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .frame(width: 58, height: 76)
            .glassEffect(player.holding ? .regular.tint(Palette.accent.opacity(0.5)).interactive() : .regular.interactive(), in: .capsule)
            .scaleEffect(player.holding ? 1.08 : 1)
            .animation(.snappy, value: player.holding)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in hold(true) }.onEnded { _ in hold(false) })
            .accessibilityElement()
            .accessibilityLabel("Hold to play twice as fast")
            .accessibilityAddTraits(player.holding ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { hold(!player.holding) } // (VoiceOver cannot hold: a double tap switches it)
        }
        .padding(.trailing, 14).padding(.bottom, 20)
    }

    private var bar: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 8) {
                act(0, "Walk to the stop")
                act(1, "Tram 9")
                act(2, "Walk to the station")
            }
            .accessibilityHidden(true)
            if player.finished {
                TourButton("Continue", action: done)
            } else if player.reduceMotion {
                TourButton("Next") { player.next() }.disabled(!player.ready)
            } else {
                TourButton("Skip the demo", quiet: true, action: done)
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
        .padding(.horizontal, 12).padding(.bottom, 4)
    }

    private func act(_ i: Int, _ name: LocalizedStringKey) -> some View {
        let now = player.act == i + 1 && !player.planVisible
        return VStack(spacing: 6) {
            Capsule().fill(.fill.secondary)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in Capsule().fill(Palette.accentInk).frame(width: geo.size.width * player.progress[i]) }
                }
                .frame(height: 5)
                .animation(.linear(duration: 0.25), value: player.progress[i])
            Text(name).font(.caption.weight(now ? .bold : .regular)).foregroundStyle(now ? .primary : .secondary)
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}

/// What the app says at a moment of the journey.
private struct DemoCardView: View {
    let card: DemoCard

    var body: some View {
        let c = content
        HStack(spacing: 14) {
            Image(systemName: c.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(c.color.ink)
                .frame(width: 46, height: 46)
                .background(c.color.fill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: c.title).font(.headline)
                Text(verbatim: c.note).font(.subheadline).foregroundStyle(.secondary)
            }
            .id(card)
            .transition(.opacity)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .animation(.easeInOut(duration: 0.25), value: card)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .onChange(of: card, initial: true) {
            AccessibilityNotification.Announcement("\(content.title). \(content.note)").post()
        }
    }

    private var content: (symbol: String, title: String, note: String, color: MapColor) {
        switch card {
        case .walkToTram: return ("figure.walk", String(localized: "Walk to tram platform B"), String(localized: "Across Hirschengraben, 40 m. Tram 9 comes in 1 min"), .sun)
        case .waiting: return ("clock.fill", String(localized: "Waiting for tram 9"), String(localized: "Bern, Hirschengraben, platform B"), .navy)
        case .onTram: return ("tram.fill", String(localized: "You’re on tram 9"), String(localized: "The app noticed that you got on. Next stop: Bern, Bahnhof"), .rose)
        case .getOff: return ("bell.fill", String(localized: "Bern, Bahnhof: get off here"), String(localized: "Then a short walk to the main entrance of the station"), .navy)
        case .walkToStation: return ("figure.walk", String(localized: "Walk to the main entrance"), String(localized: "Across Bahnhofplatz and under the Baldachin, 100 m"), .sun)
        case .arrived: return ("checkmark", String(localized: "You have arrived"), String(localized: "Bern main station, main entrance"), .navy)
        }
    }
}

/// The trip at a glance, over the map until it is there and long enough to be read: its legs come in one after the other.
private struct DemoPlan: View {
    let failed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Your trip").font(.headline).foregroundStyle(Palette.accentInk)
                Text("Hirschengraben to Bern main station").font(.largeTitle.bold()).padding(.top, 2).padding(.bottom, 28)
                leg(0, "figure.walk", .sun, "Walk to the tram", "Across Hirschengraben to platform B, 40 m")
                leg(1, "tram.fill", .rose, "Tram 9", "One stop to Bern, Bahnhof")
                leg(2, "figure.walk", .sun, "Walk to the station", "Under the Baldachin to the main entrance, 100 m")
                if failed {
                    Label("The map for the demo could not be loaded.", systemImage: "wifi.slash").font(.subheadline).foregroundStyle(Palette.alert).padding(.top, 20)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background { Rectangle().fill(.regularMaterial).ignoresSafeArea() }
        .task {
            guard !reduceMotion else { return shown = 3 }
            for i in 1...3 {
                try? await Task.sleep(for: .milliseconds(i == 1 ? 250 : 550))
                withAnimation(.smooth(duration: 0.6)) { shown = i }
            }
        }
    }

    private func leg(_ i: Int, _ symbol: String, _ color: MapColor, _ title: LocalizedStringKey, _ note: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(color.ink)
                    .frame(width: 48, height: 48).background(color.fill, in: Circle())
                if i < 2 { Capsule().fill(.tertiary).frame(width: 3, height: 26).padding(.vertical, 5) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                Text(note).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
        .opacity(shown > i ? 1 : 0)
        .offset(y: shown > i ? 0 : 14)
    }
}
