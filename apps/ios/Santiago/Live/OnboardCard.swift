import SwiftUI

/// "Already on board?" at the top of the journeys (docs/journeys.md "Already on board"): tap it and the vehicles around you are listed,
/// the one you are on first when GPS can tell; pick yours, or "I'm walking", and the journey from on board it opens.
struct OnboardCard: View {
    @Environment(AppModel.self) private var app
    @Environment(OnboardStore.self) private var store

    var body: some View {
        if isChosen || store.available {
            content
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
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
            Button { Task { await store.find() } } label: {
                HStack(spacing: 12) {
                    Text("Already on board?").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
        case .busy:
            HStack(spacing: 12) {
                ProgressView().frame(width: 36, height: 36)
                Text(verbatim: said ?? "").font(.headline)
            }
        case .pick(let picks, let walkFirst):
            VStack(alignment: .leading, spacing: 4) {
                head
                if walkFirst { walking }
                ForEach(picks, id: \.trip.tripKey) { row($0) }
                if !walkFirst { walking }
            }
        case .fail(let why, _):
            VStack(alignment: .leading, spacing: 8) {
                head
                Button { Task { await store.find() } } label: { Text("Try again") }.buttonStyle(.chip())
                if why != .noroute { walking }
            }
        case .chosen(let p):
            VStack(alignment: .leading, spacing: 8) {
                WrapLayout(spacing: 6, lineSpacing: 4) {
                    Text("On board")
                    LineBadge(p.trip.line, headsign: p.trip.headsign)
                    if let stop = app.journeys.onboardJourney?.rides.first?.to
                        .stopName
                    { Text("· get off at \(Text(verbatim: stop))").fixedSize(
                        horizontal: false,
                        vertical: true
                    ) }
                }
                .font(.headline)
                .accessibilityElement(children: .combine)
                Button("Not this vehicle?") { Task { await store.find() } }.buttonStyle(.chip())
            }
        }
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: said ?? "").font(.title3.bold()).fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity,
                alignment: .leading
            )
            if case .pick = store
                .state { RoundButton("arrow.clockwise", label: "Look again") { Task { await store.find() } } }
            CloseButton { store.reset() }
        }
    }

    private var walking: some View {
        choice { store.reset() } badge: {
            Image(systemName: "figure.walk").font(.title3.weight(.medium))
        } title: { Text("I’m walking") } detail: { Text("Not on a vehicle · journeys from here") }
    }

    private func row(_ p: OnboardStore.Pick) -> some View {
        choice { Task { await store.choose(p) } } badge: { LineBadge(p.trip.line, headsign: p.trip.headsign) } title: {
            Text(verbatim: p.trip.headsign)
        } detail: { detail(p) }
    }

    private func choice(
        _ action: @escaping () -> Void,
        @ViewBuilder badge: () -> some View,
        title: () -> Text,
        detail: () -> Text
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                badge().frame(minWidth: 44)
                VStack(alignment: .leading, spacing: 1) {
                    title().font(.body.weight(.semibold))
                    detail().font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }

    /// "Next: Zytglogge · 120 m · your way".
    private func detail(_ p: OnboardStore.Pick) -> Text {
        let rest = [
            p.hasMetres ? JourneyTimeline.distance(Double(p.metres)) : nil,
            p.bound.words
        ].compactMap { $0 }.joined(separator: " · ")
        guard !p.nextStop.isEmpty else { return Text(verbatim: rest) }
        return Text("Next: \(Text(verbatim: p.nextStop).fontWeight(.semibold))\(rest.isEmpty ? "" : " · \(rest)")")
    }
}

private extension Kante_V1_Bound {
    var words: String? {
        switch self {
        case .withYou: String(localized: "moving with you")
        case .yourWay: String(localized: "your way")
        case .otherWay: String(localized: "the other way")
        case .towards: String(localized: "heading your way")
        case .away: String(localized: "heading away")
        case .unspecified, .UNRECOGNIZED: nil
        }
    }
}

extension OnboardStore.State {
    /// What is said of it, read out as it changes.
    var said: String? {
        switch self {
        case .idle, .chosen: nil
        case .busy(let planning): planning ? String(localized: "Planning from on board…") :
            String(localized: "Finding your vehicle…")
        case .pick(let picks, _): picks
            .isEmpty ? String(localized: "No vehicle found around you") : String(localized: "Which one are you on?")
        case .fail(.gps, _): String(localized: "Waiting for your location")
        case .fail(.down, _): String(localized: "Live vehicles unavailable right now")
        case .fail(.noroute, let line): line
            .map { String(localized: "No way on from \(ShownLine($0, to: "").label)") } ??
            String(localized: "No way on from that vehicle")
        }
    }
    var isBusy: Bool { if case .busy = self { true } else { false } }
}
