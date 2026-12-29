import SwiftUI

/// Station departure board tab with live countdowns, platform badges, and tap-to-inspect trip stop lists.
struct BoardView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            stationHeader
            Divider()
            departuresContent
        }
    }

    private var stationHeader: some View {
        HStack(spacing: 8) {
            Button {
                store.openSearch(for: .boardStation)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text(store.boardStation?.name ?? store.t("Nearby departures"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                Task { await store.loadNearbyDepartures() }
            } label: {
                Image(systemName: "location.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.secondary.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.t("Nearby departures"))

            if let station = store.boardStation {
                Button {
                    Task { await store.loadDepartures(for: station) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.t("Reload"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var departuresContent: some View {
        if store.isLoadingBoard && store.departures.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text(store.t("Loading departures…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = store.boardError, store.departures.isEmpty {
            VStack(spacing: 12) {
                ErrorBanner(message: error, retryTitle: store.t("Try again")) {
                    Task {
                        if let station = store.boardStation {
                            await store.loadDepartures(for: station)
                        } else {
                            await store.loadNearbyDepartures()
                        }
                    }
                }
                Spacer()
            }
            .padding(14)
        } else if store.departures.isEmpty {
            EmptyStateView(
                symbol: "clock.badge.questionmark",
                title: store.t("Nearby departures"),
                subtitle: store.t("Show nearby departures")
            )
        } else {
            List {
                ForEach(store.departures) { item in
                    departureRow(item)
                }
            }
            .listStyle(.plain)
            .refreshable { @MainActor in
                if let station = store.boardStation {
                    await store.loadDepartures(for: station)
                }
            }
        }
    }

    private func departureRow(_ item: DepartureItem) -> some View {
        Button {
            Task {
                await store.openTrip(tripID: item.tripID, serviceDate: item.serviceDate)
            }
        } label: {
            HStack(spacing: 10) {
                LineBadge(name: item.lineName, mode: item.mode, color: item.color)
                    .frame(minWidth: 56, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.headsign)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .strikethrough(item.cancelled)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        PlatformPill(quay: item.quay, i18n: store.i18n)
                        if item.isLive && !item.cancelled {
                            Text(store.t("Live"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(SwissTime.clock(item.dep))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .strikethrough(item.cancelled)
                        DelayPill(
                            delayMinutes: item.delayMinutes,
                            cancelled: item.cancelled,
                            i18n: store.i18n
                        )
                    }
                    Text(TransitFormat.countdown(departure: item.dep, now: store.currentDate, i18n: store.i18n))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Modal sheet showing the complete stop sequence of a trip fetched via `GetTrip`.
struct TripDetailSheet: View {
    @Bindable var store: AppStore
    let trip: TripDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    LineBadge(name: trip.lineName, mode: trip.mode, color: trip.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trip.headsign)
                            .font(.headline)
                        if !trip.operatorName.isEmpty {
                            Text(trip.operatorName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if trip.cancelled {
                        DelayPill(delayMinutes: nil, cancelled: true, i18n: store.i18n)
                    } else if trip.liveStatus.isLive {
                        Text(store.t("Live"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }

            Section(store.t("Stops")) {
                ForEach(trip.calls) { call in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let arr = call.arrival {
                                Text(SwissTime.clock(arr))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let dep = call.departure {
                                Text(SwissTime.clock(dep))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                        }
                        .frame(width: 48, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(call.quay.stationName)
                                .font(.subheadline.weight(.medium))
                                .strikethrough(call.skipped)
                            PlatformPill(quay: call.quay, i18n: store.i18n)
                        }

                        Spacer()

                        if let delay = TransitFormat
                            .delay(seconds: call.departureDelaySeconds ?? call.arrivalDelaySeconds)
                        {
                            Text(delay)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .navigationTitle("\(trip.lineName) \(trip.headsign)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(store.t("Done")) {
                    store.closeTrip()
                    dismiss()
                }
            }
        }
    }
}
