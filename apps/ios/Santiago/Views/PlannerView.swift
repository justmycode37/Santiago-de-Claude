import SwiftUI

/// Journey planner tab: origin/destination/via selectors, departure/arrival time picker, mode/accessibility filters, and journey list.
struct PlannerView: View {
    @Bindable var store: AppStore
    @State private var showOptions = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                routeFieldsCard
                timeAndOptionsBar
                if showOptions {
                    optionsPanel
                }
                resultsSection
            }
            .padding(14)
        }
    }

    // MARK: - Route Fields

    private var routeFieldsCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(spacing: 8) {
                    placeFieldButton(
                        symbol: "circle.fill",
                        tint: .green,
                        placeholder: store.t("Where from?"),
                        value: store.origin?.name
                    ) {
                        store.openSearch(for: .origin)
                    }

                    ForEach(Array(store.filter.viaPlaces.enumerated()), id: \.offset) { index, via in
                        HStack(spacing: 6) {
                            placeFieldButton(
                                symbol: "smallcircle.filled.circle",
                                tint: .orange,
                                placeholder: store.t("Via"),
                                value: via.name
                            ) {
                                store.openSearch(for: .via(index))
                            }
                            Button {
                                Task { await store.removeVia(at: index) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    placeFieldButton(
                        symbol: "flag.fill",
                        tint: .red,
                        placeholder: store.t("Where to?"),
                        value: store.destination?.name
                    ) {
                        store.openSearch(for: .destination)
                    }
                }

                VStack(spacing: 8) {
                    Button {
                        Task { await store.swapOriginAndDestination() }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(Color.secondary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(store.t("Swap start and destination"))

                    if store.filter.viaPlaces.count < 3 {
                        Button {
                            store.openSearch(for: .via(store.filter.viaPlaces.count))
                        } label: {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(Color.secondary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.t("Add a via stop"))
                    }

                    if store.origin != nil || store.destination != nil {
                        Button {
                            store.clearRoute()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(Color.secondary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.t("Clear"))
                    }
                }
            }
        }
    }

    private func placeFieldButton(
        symbol: String,
        tint: Color,
        placeholder: String,
        value: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(tint)
                    .frame(width: 14)
                Text(value ?? placeholder)
                    .font(.subheadline.weight(value == nil ? .regular : .medium))
                    .foregroundStyle(value == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Time & Options Controls

    private var timeAndOptionsBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Button(store.t("Leave now")) {
                        Task { await store.setTimeMode(useCurrentTime: true, arriveBy: false) }
                    }
                    Button(store.t("Leave at")) {
                        Task { await store.setTimeMode(useCurrentTime: false, arriveBy: false) }
                    }
                    Button(store.t("Arrive by")) {
                        Task { await store.setTimeMode(useCurrentTime: false, arriveBy: true) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock")
                        Text(timeModeLabel)
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                if !store.filter.useCurrentTime {
                    DatePicker(
                        "",
                        selection: Binding(
                            get: { store.filter.time },
                            set: { newTime in Task { await store.setFilterTime(newTime) } }
                        ),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showOptions.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text(store.t("Options"))
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        showOptions ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var timeModeLabel: String {
        if store.filter.useCurrentTime {
            return store.t("Leave now")
        }
        return store.filter.arriveBy ? store.t("Arrive by") : store.t("Leave at")
    }

    private var optionsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TransitMode.filterCases) { mode in
                        let selected = store.filter.allowedModes.contains(mode)
                        ModeFilterChip(
                            mode: mode,
                            isSelected: selected,
                            label: store.t(mode.i18nKey)
                        ) {
                            Task { await store.toggleAllowedMode(mode) }
                        }
                    }
                }
            }

            Toggle(
                store.t("Step-free"),
                isOn: Binding(
                    get: { store.filter.stepFree },
                    set: { enabled in Task { await store.setStepFree(enabled) } }
                )
            )
            .font(.subheadline)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Results List

    @ViewBuilder
    private var resultsSection: some View {
        if let error = store.planError {
            ErrorBanner(message: error, retryTitle: store.t("Try again")) {
                Task { await store.plan() }
            }
        }

        if store.isPlanning && store.journeys.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text(store.t("Finding a connection…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 24)
        } else if store.journeys.isEmpty && store.walkOnlyJourney == nil {
            EmptyStateView(
                symbol: "tram.fill",
                title: store.t("Where to?"),
                subtitle: store.t("Choose where from")
            )
        } else {
            if store.earlierCursor != nil {
                Button {
                    Task { await store.loadEarlier() }
                } label: {
                    Label(store.t("Earlier"), systemImage: "chevron.up")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.isPlanning)
            }

            ForEach(store.journeys) { journey in
                journeyCard(journey)
            }

            if let walkOnly = store.walkOnlyJourney {
                journeyCard(walkOnly, isWalkOnly: true)
            }

            if store.laterCursor != nil {
                Button {
                    Task { await store.loadLater() }
                } label: {
                    Label(store.t("Later"), systemImage: "chevron.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.isPlanning)
            }
        }
    }

    private func journeyCard(_ journey: JourneySummary, isWalkOnly: Bool = false) -> some View {
        let isSelected = store.selectedJourney?.id == journey.id
        return Button {
            store.selectJourney(journey, openDetail: true)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(SwissTime.clock(journey.dep)) – \(SwissTime.clock(journey.arr))")
                        .font(.headline.monospacedDigit())
                        .strikethrough(journey.isCancelled)

                    DelayPill(
                        delayMinutes: journey.firstDelayMinutes,
                        cancelled: journey.isCancelled,
                        i18n: store.i18n
                    )

                    Spacer()

                    Text(TransitFormat.duration(seconds: journey.durationSeconds))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    if isWalkOnly || journey.rideLegs.isEmpty {
                        Label(store.t("On foot"), systemImage: "figure.walk")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(journey.rideLegs.prefix(5)) { ride in
                            LineBadge(name: ride.lineName, mode: ride.mode, color: ride.color, compact: true)
                        }
                    }

                    Spacer()

                    if journey.transfers == 0 && !journey.rideLegs.isEmpty {
                        Text(store.t("Direct"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if journey.transfers > 0 {
                        Text("\(journey.transfers)×")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                if let firstRide = journey.rideLegs.first {
                    HStack(spacing: 8) {
                        PlatformPill(quay: firstRide.from.quay, i18n: store.i18n)
                        if journey.walkMeters > 0 {
                            Label(TransitFormat.distance(meters: journey.walkMeters), systemImage: "figure.walk")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.lastPlanRealtime {
                            Text(store.t("Live"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}
