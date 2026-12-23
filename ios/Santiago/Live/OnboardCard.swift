import SwiftUI

/// "Already on board?" at the top of the journeys (docs/journeys.md "Already on board"): tap it and the vehicles around you are listed,
/// the one you are on first when GPS can tell; pick yours, or "I'm walking", and the journey from on board it opens.
struct OnboardCard: View {
    @Environment(AppModel.self) private var app
    @Environment(OnboardStore.self) private var store

    var body: some View {
        if store.available {
            Section {
                content
                    .listRowSeparator(.hidden)
            }
            .onChange(of: tripKey) { _, _ in store.reset() }
        }
    }

    private var tripKey: String { "\(app.from?.id ?? "")|\(app.to?.id ?? "")" }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .idle:
            Button { Task { await store.find() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tram.fill").font(.title3).foregroundStyle(Palette.accentInk)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Already on board?").font(.headline)
                        Text("Tell me where to get off").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        case .busy(let planning):
            HStack(spacing: 10) {
                ProgressView()
                Text(planning ? "Planning from on board…" : "Looking for your vehicle…").foregroundStyle(.secondary)
            }
        case .pick(let picks, let walkFirst):
            VStack(alignment: .leading, spacing: 10) {
                Text(picks.isEmpty ? "No vehicle near you" : "Which one are you on?").font(.headline)
                if walkFirst { walking }
                ForEach(picks) { p in pickRow(p) }
                if !walkFirst { walking }
                Button("Look again") { Task { await store.find() } }.font(.subheadline)
            }
        case .fail(let why, let line):
            VStack(alignment: .leading, spacing: 8) {
                Label(message(why, line), systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Palette.warn)
                HStack {
                    Button("Try again") { Task { await store.find() } }.buttonStyle(.bordered)
                    walkingButton
                }
            }
        case .chosen(let p):
            HStack(spacing: 10) {
                Text("On board").font(.subheadline).foregroundStyle(.secondary)
                LineBadge(p.trip.line, headsign: p.trip.headsign)
                Spacer()
                Button("Not this vehicle?") { Task { await store.find() } }.font(.subheadline)
            }
        }
    }

    private func message(_ why: OnboardStore.Why, _ line: Kante_V1_Line?) -> String {
        switch why {
        case .gps: "No position yet. Wait for your location, then try again."
        case .down: "The engine did not answer."
        case .noroute: line.map { "No way on from \($0.name)." } ?? "No way on from that vehicle."
        }
    }

    private var walking: some View { walkingButton }

    private var walkingButton: some View {
        Button { store.reset() } label: { Label("I'm walking", systemImage: "figure.walk") }
            .buttonStyle(.bordered)
    }

    private func pickRow(_ p: OnboardStore.Pick) -> some View {
        Button { Task { await store.choose(p) } } label: {
            HStack(spacing: 10) {
                LineBadge(p.trip.line, headsign: p.trip.headsign)
                VStack(alignment: .leading, spacing: 2) {
                    Text("to \(p.trip.headsign)").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail(p)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// "Next: Zytglogge · moving with you", "120 m away · your direction".
    private func detail(_ p: OnboardStore.Pick) -> String {
        var parts: [String] = []
        if let n = p.next { parts.append("Next: \(n)") }
        if p.track { parts.append("moving with you") }
        else {
            if let d = p.distM { parts.append("\(TripStatusBuilder.distance(d)) away") }
            if let t = p.turn { parts.append(abs(t) < 45 ? "your direction" : abs(t) > 135 ? "the other way" : "across") }
            else if p.toward == true { parts.append("towards your destination") }
        }
        return parts.joined(separator: " · ")
    }
}
