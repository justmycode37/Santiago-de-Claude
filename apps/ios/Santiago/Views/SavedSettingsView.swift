import SwiftUI

/// Saved places, saved journeys, and recent search history tab.
struct SavedView: View {
    @Bindable var store: AppStore

    var body: some View {
        List {
            Section(store.t("Saved places")) {
                if store.savedPlaces.isEmpty {
                    Text(store.t("No results"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.savedPlaces) { place in
                        savedPlaceRow(place)
                    }
                }
            }

            Section(store.t("Saved journeys")) {
                if store.savedJourneys.isEmpty {
                    Text(store.t("No results"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.savedJourneys) { item in
                        savedJourneyRow(item)
                    }
                    .onDelete { offsets in
                        for id in offsets.map({ store.savedJourneys[$0].id }) {
                            store.removeSavedJourney(id: id)
                        }
                    }
                }
            }

            if !store.recentPlaces.isEmpty {
                Section {
                    ForEach(store.recentPlaces.prefix(8)) { place in
                        Button {
                            Task { await store.selectPlace(place, for: .destination) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.secondary)
                                Text(place.name)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                    }
                    Button(role: .destructive) {
                        store.clearRecentPlaces()
                    } label: {
                        Label(store.t("Clear search history"), systemImage: "trash")
                    }
                } header: {
                    Text(store.t("Recent"))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func savedPlaceRow(_ place: AppPlace) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await store.selectPlace(place, for: .destination) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: place.kind.symbolName)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if let detail = place.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            if place.isStation {
                Button {
                    Task { await store.selectPlace(place, for: .boardStation) }
                } label: {
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            Button {
                store.toggleSavedPlace(place)
            } label: {
                Image(systemName: "bookmark.slash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
    }

    private func savedJourneyRow(_ item: SavedJourney) -> some View {
        Button {
            Task { await store.openSavedJourney(item) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(store.t("{1} to {2}", item.from.name, item.to.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text("\(SwissTime.clock(item.dep)) – \(SwissTime.clock(item.arr))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !item.lineSummary.isEmpty {
                        Text(item.lineSummary.joined(separator: " · "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}

/// Settings tab controlling appearance, language, walking speed, accessibility, live vehicles, and Kante server info.
struct SettingsView: View {
    @Bindable var store: AppStore

    var body: some View {
        Form {
            Section(store.t("Settings")) {
                Picker(
                    store.t("Language"),
                    selection: Binding(
                        get: { store.settings.language },
                        set: { value in store.updateSettings { $0.language = value } }
                    )
                ) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeLabel).tag(lang)
                    }
                }

                Picker(
                    store.t("Dark mode"),
                    selection: Binding(
                        get: { store.settings.theme },
                        set: { value in store.updateSettings { $0.theme = value } }
                    )
                ) {
                    Text(AppLanguage.system.nativeLabel).tag(AppTheme.system)
                    Text(store.t("Switch to light")).tag(AppTheme.light)
                    Text(store.t("Switch to dark")).tag(AppTheme.dark)
                }

                Toggle(
                    store.t("Live vehicles"),
                    isOn: Binding(
                        get: { store.settings.showLiveVehicles },
                        set: { value in store.updateSettings { $0.showLiveVehicles = value } }
                    )
                )
            }

            Section(store.t("Accessibility")) {
                Picker(
                    store.t("Walking speed"),
                    selection: Binding(
                        get: { store.settings.walkSpeed },
                        set: { value in store.updateSettings { $0.walkSpeed = value } }
                    )
                ) {
                    ForEach(WalkSpeedPreset.allCases) { preset in
                        Text(store.t(preset.i18nKey)).tag(preset)
                    }
                }

                Toggle(
                    store.t("Step-free"),
                    isOn: Binding(
                        get: { store.settings.stepFree },
                        set: { value in store.updateSettings { $0.stepFree = value } }
                    )
                )

                Toggle(
                    store.t("Fewer stairs"),
                    isOn: Binding(
                        get: { store.settings.avoidStairs },
                        set: { value in store.updateSettings { $0.avoidStairs = value } }
                    )
                )
            }

            Section(store.t("Timetable")) {
                HStack {
                    Text(store.t("About"))
                    Spacer()
                    Text(OwnServer.address)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let meta = store.serverMeta {
                    if !meta.validFrom.isEmpty || !meta.validTo.isEmpty {
                        HStack {
                            Text(store.t("Timetable"))
                            Spacer()
                            Text("\(meta.validFrom) – \(meta.validTo)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Text(store.t("Live"))
                        Spacer()
                        Text(meta.realtimeEnabled ? "\(meta.realtimeTrips)" : store.t("Planned"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(meta.realtimeEnabled ? Color.green : Color.secondary)
                    }

                    if meta.stationCount > 0 {
                        HStack {
                            Text(store.t("Stops"))
                            Spacer()
                            Text("\(meta.stationCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button(store.t("Reload")) {
                    Task { await store.loadMeta() }
                }
                .disabled(store.isLoadingMeta)
            }
        }
    }
}
