import SwiftUI

/// Detailed leg-by-leg view of a planned journey with expandable intermediate stops, walk instructions,
/// platform/sector badges, live refresh, save bookmark, and cross-platform ShareLink.
struct JourneyDetailView: View {
    @Bindable var store: AppStore
    let journey: JourneySummary

    @State private var expandedRideIDs: Set<String> = []
    @State private var expandedWalkIDs: Set<String> = []
    @Environment(\.dismiss) private var dismiss

    private var activeJourney: JourneySummary {
        if let updated = store.journeys.first(where: { $0.id == journey.id }) {
            return updated
        }
        return journey
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryHeader
                actionButtonsRow
                if !activeJourney.alerts.isEmpty {
                    alertsSection
                }
                legsTimeline
            }
            .padding(16)
        }
        .navigationTitle(store.t("Journey details"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(store.t("Done")) {
                    dismiss()
                }
            }
        }
    }

    private var summaryHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(SwissTime.clock(activeJourney.dep)) – \(SwissTime.clock(activeJourney.arr))")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .strikethrough(activeJourney.isCancelled)

                DelayPill(
                    delayMinutes: activeJourney.firstDelayMinutes,
                    cancelled: activeJourney.isCancelled,
                    i18n: store.i18n
                )

                Spacer()

                Text(TransitFormat.duration(seconds: activeJourney.durationSeconds))
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            if let from = activeJourney.fromPlace?.name, let to = activeJourney.toPlace?.name {
                Text(store.t("{1} to {2}", from, to))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                if activeJourney.transfers == 0 && !activeJourney.rideLegs.isEmpty {
                    Label(store.t("Direct"), systemImage: "arrow.right")
                } else if activeJourney.transfers > 0 {
                    Label("\(activeJourney.transfers)×", systemImage: "arrow.triangle.branch")
                }
                if activeJourney.walkMeters > 0 {
                    Label(
                        TransitFormat.distance(meters: activeJourney.walkMeters),
                        systemImage: "figure.walk"
                    )
                }
                Spacer()
                if store.lastPlanRealtime {
                    Label(store.t("Live"), systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.green)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 8) {
            Button {
                Task { await store.refreshSelectedJourney() }
            } label: {
                if store.isRefreshingJourney {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(store.t("Update times"), systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .disabled(store.isRefreshingJourney || activeJourney.rideLegs.isEmpty)

            Button {
                store.toggleSavedJourney(activeJourney)
            } label: {
                let saved = store.isJourneySaved(activeJourney)
                Label(
                    saved ? store.t("Saved ✓") : store.t("Save journey"),
                    systemImage: saved ? "bookmark.fill" : "bookmark"
                )
            }
            .buttonStyle(.bordered)

            if let shareURL = store.shareURL(for: activeJourney) {
                ShareLink(item: shareURL) {
                    Label(store.t("Share"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.caption.weight(.semibold))
    }

    private var alertsSection: some View {
        VStack(spacing: 8) {
            ForEach(activeJourney.alerts) { alert in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: alert
                        .severity == .severe ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(alert.severity == .severe ? .red : .orange)
                    Text(alert.text)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((alert.severity == .severe ? Color.red : Color.orange).opacity(0.12))
                )
            }
        }
    }

    private var legsTimeline: some View {
        VStack(spacing: 12) {
            ForEach(activeJourney.legs) { leg in
                switch leg {
                case .ride(let ride):
                    rideLegCard(ride)
                case .walk(let walk):
                    walkLegCard(walk)
                }
            }
        }
    }

    private func rideLegCard(_ ride: RideLegSummary) -> some View {
        let isExpanded = expandedRideIDs.contains(ride.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LineBadge(name: ride.lineName, mode: ride.mode, color: ride.color)
                Text(ride.headsign)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if ride.cancelled {
                    DelayPill(delayMinutes: nil, cancelled: true, i18n: store.i18n)
                } else if ride.liveStatus.isLive {
                    Text(store.t("Live"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(rgb: ride.color.backgroundRGB))
                    .frame(width: 5)

                VStack(alignment: .leading, spacing: 10) {
                    stopRow(stop: ride.from, time: ride.departureTime, delaySeconds: ride.from.departureDelaySeconds)

                    if !ride.intermediate.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isExpanded {
                                    expandedRideIDs.remove(ride.id)
                                } else {
                                    expandedRideIDs.insert(ride.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption2.weight(.bold))
                                Text(store.t("{1} stops", "\(ride.stopCount)"))
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(ride.intermediate) { call in
                                    HStack(spacing: 8) {
                                        Text(SwissTime.clock(call.departure ?? call.arrival ?? 0))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, alignment: .leading)
                                        Text(call.quay.stationName)
                                            .font(.caption)
                                            .strikethrough(call.skipped)
                                            .foregroundStyle(call.skipped ? .secondary : .primary)
                                        Spacer()
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    stopRow(stop: ride.to, time: ride.arrivalTime, delaySeconds: ride.to.arrivalDelaySeconds)
                }
            }

            HStack {
                Button {
                    dismiss()
                    Task {
                        try? await Task.sleep(nanoseconds: 360_000_000)
                        await store.openTrip(tripID: ride.tripID, serviceDate: ride.serviceDate)
                    }
                } label: {
                    Label(store.t("Stops"), systemImage: "list.bullet")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)

                Spacer()

                Button {
                    store.focusMap(around: ride.path)
                    dismiss()
                } label: {
                    Label(store.t("Show on map"), systemImage: "map")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func stopRow(stop: StopCallItem, time: UInt32, delaySeconds: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(SwissTime.clock(time))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 46, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(stop.quay.stationName)
                    .font(.subheadline.weight(.medium))
                    .strikethrough(stop.skipped)
                HStack(spacing: 6) {
                    PlatformPill(quay: stop.quay, i18n: store.i18n)
                    if let delay = TransitFormat.delay(seconds: delaySeconds) {
                        Text(delay)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle((delaySeconds ?? 0) > 0 ? .red : .green)
                    }
                }
            }
            Spacer()
        }
    }

    private func walkLegCard(_ walk: WalkLegSummary) -> some View {
        let isExpanded = expandedWalkIDs.contains(walk.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "figure.walk")
                    .foregroundStyle(Color.accentColor)
                Text(
                    store.t(
                        "Walk {1}",
                        "\(TransitFormat.duration(seconds: walk.durationSeconds)) · \(TransitFormat.distance(meters: walk.distanceMeters))"
                    )
                )
                .font(.subheadline.weight(.medium))
                Spacer()
                if walk.stepFree {
                    Image(systemName: "figure.roll")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if walk.stairsUp > 0 || walk.stairsDown > 0 || walk.lifts > 0 || walk.escalators > 0 {
                HStack(spacing: 10) {
                    if walk.lifts > 0 {
                        Label("\(walk.lifts)", systemImage: "arrow.up.arrow.down.square")
                    }
                    if walk.escalators > 0 {
                        Label("\(walk.escalators)", systemImage: "stairs")
                    }
                    if walk.stairsUp + walk.stairsDown > 0 {
                        Label("\(walk.stairsUp + walk.stairsDown)", systemImage: "figure.stairs")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if !walk.steps.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isExpanded {
                            expandedWalkIDs.remove(walk.id)
                        } else {
                            expandedWalkIDs.insert(walk.id)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.bold))
                        Text(store.t("Walking directions"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(walk.steps) { step in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: step.symbolName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)
                                Text(step.text)
                                    .font(.caption)
                                Spacer()
                                if step.distanceMeters > 0 {
                                    Text(TransitFormat.distance(meters: step.distanceMeters))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
