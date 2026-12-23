import SwiftUI

/// A vehicle tapped on the map (src/app/live-vehicles.ts popup, vehicle-follow.ts): its line and where it goes, how late it
/// is and how sure that is, and the stops it still has to call at (`GetTrip`, asked again every 30 s). "Follow" puts the
/// camera on it.
struct VehicleCardScreen: View {
    let key: String

    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(OnboardStore.self) private var onboard

    @State private var trip: Kante_V1_Trip?
    @State private var failed = false

    private var vehicle: Kante_V1_Vehicle? { vehicles.vehicle(key) }
    private var line: Kante_V1_Line? { vehicle?.line ?? trip?.line }

    var body: some View {
        List {
            if let line {
                Section {
                    header(line)
                    status
                }
                .listRowSeparator(.hidden)
            }
            actions
            stops
        }
        .listStyle(.plain)
        .softEdges()
        .navigationTitle(Text("Vehicle"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vehicles.selectedKey = key }
        .onDisappear {
            if vehicles.selectedKey == key { vehicles.selectedKey = nil }
            if vehicles.followedKey == key { vehicles.stopFollowing() }
        }
        .task(id: key) { await load() }
    }

    // MARK: Header

    private func header(_ line: Kante_V1_Line) -> some View {
        let headsign = vehicle?.headsign ?? trip?.headsign ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            LineBadge(line, headsign: headsign)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            Text(headsign.isEmpty ? "—" : headsign).font(.title3.weight(.semibold)).lineLimit(2)
        }
    }

    /// How late, and how sure the engine is of where it is.
    @ViewBuilder private var status: some View {
        let info = trip?.liveInfo ?? vehicle?.liveInfo
        let honest = LiveText.honesty(info, LiveText.Context(basis: vehicle?.basis ?? .unspecified), detailed: true)
        VStack(alignment: .leading, spacing: 4) {
            if let next = nextCall, next.delayMinutes != 0 {
                Label(next.delayMinutes > 0 ? "\(next.delayMinutes) min late" : "\(-next.delayMinutes) min early",
                      systemImage: next.delayMinutes > 0 ? "clock.badge.exclamationmark" : "clock")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(next.delayMinutes > 0 ? Palette.alert : .primary)
            } else if info != nil, LiveText.isLive(info) {
                Label("On time", systemImage: "checkmark.circle").font(.subheadline.weight(.semibold))
            }
            if trip?.cancelled == true {
                Label("Cancelled", systemImage: "xmark.octagon").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert)
            }
            if vehicle?.extra == true {
                Text("Extra journey, not in the timetable").font(.footnote).foregroundStyle(.secondary)
            }
            if !honest.text.isEmpty {
                Text(honest.text).font(.footnote).foregroundStyle(.secondary)
            }
            if vehicle == nil, trip != nil {
                Text("Not on the map right now").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The stop it is heading for (or standing at).
    private var nextCall: Kante_V1_StopCall? {
        guard let trip else { return nil }
        if let v = vehicle { return trip.calls.first { $0.seq == v.nextSeq } }
        let p = trip.position
        return trip.calls.first { $0.seq == (p.hasNextSeq ? p.nextSeq : p.seq) } ?? trip.calls.first
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        Section {
            HStack(spacing: 8) {
                if vehicles.followedKey == key {
                    Button { vehicles.stopFollowing() } label: { Label("Stop following", systemImage: "location.slash") }
                        .buttonStyle(.bordered)
                } else {
                    // (while a trip is followed the map follows you)
                    Button { vehicles.follow(key) } label: { Label("Follow", systemImage: "location.viewfinder") }
                        .buttonStyle(.bordered)
                        .disabled(vehicle == nil)
                }
                // on it already: the journey from on board it, to the destination chosen
                if onboard.available {
                    Button { Task { await onboard.choose(vehicle: key) } } label: { Label("I'm on this", systemImage: "figure.wave") }
                        .buttonStyle(.bordered)
                }
            }
        }
        .listRowSeparator(.hidden)
    }

    // MARK: Stops

    @ViewBuilder private var stops: some View {
        if let trip {
            let from = vehicle?.nextSeq ?? (trip.position.hasNextSeq ? trip.position.nextSeq : trip.position.seq)
            let rows = trip.calls(from: from)
            if !rows.isEmpty {
                Section("Next stops") {
                    ForEach(rows.prefix(8), id: \.seq) { c in
                        HStack(spacing: 10) {
                            StopTimeView(expected: c.liveArr, aimed: c.hasAimedArr ? c.aimedArr : c.hasAimedDep ? c.aimedDep : nil,
                                         late: max(0, c.delayMinutes), stacked: true)
                                .frame(width: 56, alignment: .leading)
                            Text(c.stopName).font(.body)
                            Spacer()
                            if c.platform != "–" {
                                Text(c.platform).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if c.hasPlannedLabel {
                                Image(systemName: "arrow.triangle.swap").foregroundStyle(Palette.warn).accessibilityLabel("Platform changed")
                            }
                        }
                    }
                }
            }
        } else if failed {
            Section {
                Label("The stops can't be loaded right now.", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                Button("Try again") { Task { await load(once: true) } }
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity) }.listRowSeparator(.hidden)
        }
    }

    // MARK: Loading

    private func load(once: Bool = false) async {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        repeat {
            var request = Kante_V1_TripRequest()
            request.id = parts[0]
            request.date = parts[1]
            do {
                trip = try await app.kante.trip(request)
                failed = false
            } catch is CancellationError {
                return
            } catch {
                if trip == nil { failed = true }
            }
            if once { return }
            try? await Task.sleep(for: .seconds(30))
        } while !Task.isCancelled
    }
}
