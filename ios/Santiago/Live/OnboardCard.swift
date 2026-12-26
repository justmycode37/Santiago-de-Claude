import SwiftUI

/// "Already on board?" at the top of the journeys (docs/journeys.md "Already on board"): tap it and the vehicles around you are listed,
/// the one you are on first when GPS can tell; pick yours, or "I'm walking", and the journey from on board it opens.
struct OnboardCard: View {
    @Environment(AppModel.self) private var app
    @Environment(OnboardStore.self) private var store
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        if isChosen || (store.available && !tracking.isTracking) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .journeyCard()
                .animation(.snappy(duration: 0.25), value: step)
                .onChange(of: tripKey) { _, _ in store.reset() }
                .onChange(of: said) { _, now in if let now { AccessibilityNotification.Announcement(now).post() } }
        }
    }

    private var tripKey: String { "\(app.from?.id ?? "")|\(app.to?.id ?? "")" }
    private var isChosen: Bool { if case .chosen = store.state { return true }; return false }
    private var step: Int {
        switch store.state { case .idle: 0; case .busy: 1; case .pick: 2; case .fail: 3; case .chosen: 4 }
    }
    private var said: String? { store.state.said }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .idle:
            Button { Task { await store.find() } } label: { JourneyCardRow { Icon(WebIcon.K.tram, size: 20) } text: { Text("Already on board?").sheetType(16, 700) } }
                .buttonStyle(JourneyCardStyle())
        case .busy:
            JourneyCardRow(isBusy: true) { Icon(WebIcon.K.tram, size: 20) } text: { Text(verbatim: said ?? "").sheetType(16, 700) }
        case .pick(let picks, let walkFirst):
            VStack(alignment: .leading, spacing: 0) {
                question(isBold: true) { Button { Task { await store.find() } } label: { sign(WebIcon.K.refresh) }.accessibilityLabel("Look again") }
                if walkFirst { walking }
                ForEach(picks) { row($0) }
                if !walkFirst { walking }
            }
            .padding(.bottom, 6)
        case .fail(let why, _):
            VStack(alignment: .leading, spacing: 0) {
                question(isBold: false) {
                    Button { Task { await store.find() } } label: { HStack(spacing: 8) { Icon(WebIcon.K.refresh, size: 16); Text("Try again") } }.buttonStyle(.pill(.small))
                }
                if why != .noroute { walking.padding(.bottom, 6) }
            }
        case .chosen(let p):
            VStack(spacing: 8) {
                WrapLayout(spacing: 6, lineSpacing: 4) {
                    Text("On board")
                    LineBadge(p.trip.line, headsign: p.trip.headsign)
                    if let stop = app.journeys.onboardJourney?.rides.first?.to.stopName { Text("· get off at \(Text(verbatim: stop))").fixedSize(horizontal: false, vertical: true) }
                }
                .sheetType(16, 700)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 15).padding(.horizontal, 12)
                .accessibilityElement(children: .combine)
                Button { Task { await store.find() } } label: { Text("Not this vehicle?").type(14, line: 20).underline().foregroundStyle(Palette.ink2).padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(PressFade())
            }
            .padding(.bottom, 4)
        }
    }

    /// What is asked or said, with a button and the ✕ (`.ob-q`).
    private func question(isBold: Bool, @ViewBuilder again: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: said ?? "").sheetType(16, isBold ? 700 : 400).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            again()
            Button { store.reset() } label: { sign(WebIcon.K.close) }.accessibilityLabel("Close")
        }
        .buttonStyle(PressFade())
        .frame(minHeight: 48)
        .padding(.vertical, 4).padding(.leading, 16).padding(.trailing, 4)
    }

    private func sign(_ icon: WebIcon) -> some View { Icon(icon, size: 16).foregroundStyle(Palette.ink2).frame(width: 44, height: 44).contentShape(Circle()) }

    private var walking: some View {
        choice { store.reset() } badge: {
            Icon(WebIcon.K.walk, size: 18).frame(width: 32, height: 32).background(Palette.tonal, in: Circle())
        } title: { Text("I’m walking") } detail: { Text("Not on a vehicle · journeys from here") }
    }

    private func row(_ p: OnboardStore.Pick) -> some View {
        choice { Task { await store.choose(p) } } badge: { LineBadge(ShownLine(p.trip.line, to: p.trip.headsign), size: .small) } title: { Text(verbatim: p.trip.headsign) } detail: { detail(p) }
    }

    /// `.ob-pick`
    private func choice(_ action: @escaping () -> Void, @ViewBuilder badge: () -> some View, title: () -> Text, detail: () -> Text) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                badge()
                VStack(alignment: .leading, spacing: 0) {
                    title().sheetType(16, 700).lineLimit(1)
                    detail().sheetType(14).foregroundStyle(Palette.ink2)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(WebIcon.K.right, size: 16).foregroundStyle(Palette.ink2)
            }
            .padding(.vertical, 6).padding(.horizontal, 16)
            .frame(minHeight: 48)
        }
        .buttonStyle(JourneyCardStyle(corner: 0))
    }

    /// "Next: Zytglogge · 120 m · your way".
    private func detail(_ p: OnboardStore.Pick) -> Text {
        let rest = [p.distM.map(JourneyTimeline.distance), OnboardModel.way(track: p.track, turn: p.turn, toward: p.toward)].compactMap { $0 }.joined(separator: " · ")
        guard let next = p.next else { return Text(verbatim: rest) }
        return Text("Next: \(Text(verbatim: next).fontWeight(.semibold))\(rest.isEmpty ? "" : " · \(rest)")")
    }
}

/// A card above the journeys (`.obcard`).
extension View {
    func journeyCard() -> some View { background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .circular)).clipShape(RoundedRectangle(cornerRadius: 16, style: .circular)).padding(.bottom, 8) }
}

/// The one thing such a card offers (`.ob-ask`): an icon in a circle, words, and an arrow.
struct JourneyCardRow<Sign: View, Words: View>: View {
    var isBusy = false
    @ViewBuilder let sign: Sign
    @ViewBuilder let text: Words
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var dim = false

    var body: some View {
        HStack(spacing: 12) {
            sign.frame(width: 36, height: 36).background(Palette.tonal, in: Circle())
                .opacity(dim ? 0.4 : 1)
                .onAppear { if isBusy, !still { withAnimation(.easeInOut(duration: 0.6).repeatForever()) { dim = true } } }
            VStack(alignment: .leading, spacing: 0) { text }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            if !isBusy { Icon(WebIcon.K.right, size: 16).foregroundStyle(Palette.ink2) }
        }
        .foregroundStyle(Palette.ink)
        .padding(.vertical, 10).padding(.horizontal, 16)
        .frame(minHeight: 56)
    }
}

/// Darker while it is pressed.
struct JourneyCardStyle: PrimitiveButtonStyle {
    var corner: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(corner: corner)) }

    private struct Look: ButtonStyle {
        let corner: CGFloat
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background { if configuration.isPressed { RoundedRectangle(cornerRadius: corner, style: .circular).fill(Palette.tonal) } }.contentShape(Rectangle())
        }
    }
}

extension OnboardStore.State {
    /// What is said of it, read out as it changes.
    var said: String? {
        switch self {
        case .idle, .chosen: nil
        case .busy(let planning): planning ? String(localized: "Planning from on board…") : String(localized: "Finding your vehicle…")
        case .pick(let picks, _): picks.isEmpty ? String(localized: "No vehicle found around you") : String(localized: "Which one are you on?")
        case .fail(.gps, _): String(localized: "Waiting for your location")
        case .fail(.down, _): String(localized: "Live vehicles unavailable right now")
        case .fail(.noroute, let line): line.map { String(localized: "No way on from \(ShownLine($0, to: "").label)") } ?? String(localized: "No way on from that vehicle")
        }
    }
    var isBusy: Bool { if case .busy = self { true } else { false } }
}
