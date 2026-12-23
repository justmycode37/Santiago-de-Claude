import SwiftUI

/// The journey planner's sheet: where from and to, when, and the journeys the engine offers (docs/journeys.md,
/// src/app/sheet-content.ts). Tapping a journey chooses it (the map draws it) and opens its steps.
struct JourneysScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SettingsStore.self) private var settings

    @Environment(\.scenePhase) private var scenePhase

    @State private var editing: TripEnd?
    @State private var showTime = false
    /// What the map was last fitted to (`JourneyFit`).
    @State private var fitted: String?

    /// What decides that the journeys are planned again: the two ends, as chosen.
    private var tripKey: String { "\(app.from?.id ?? "here")|\(app.to?.id ?? "")|\(app.origin != nil)" }

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                endpoints
                chips
            }
            .listRowSeparator(.hidden)

            OnboardCard()

            switch store.phase {
            case .idle:
                hint("Choose a destination", detail: "Search for a place and tap Directions, or fill in To above.", symbol: "mappin.and.ellipse")
            case .loading where store.journeys.isEmpty && store.walkOnly == nil:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for journeys…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
                .listRowSeparator(.hidden)
            case .noRoute:
                hint("No journey found", detail: "The engine found no way from here to there at that time. Try another time or place.", symbol: "tram.fill.tunnel")
            case .failed(let message):
                hint("Can't plan a journey", detail: message, symbol: "wifi.exclamationmark") {
                    Button("Try again") { store.plan() }.buttonStyle(.bordered)
                }
            default:
                results
            }
        }
        .listStyle(.plain)
        .navigationTitle("Journeys")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh() }
        .task(id: tripKey) { store.planIfNeeded() }
        .sheet(item: $editing) { end in
            PlacePicker(end: end) { place in
                if end == .from { app.from = place } else { app.to = place }
                store.plan()
            }
        }
        .sheet(isPresented: $showTime) {
            JourneyTimeSheet(query: $store.query) { store.plan() }
        }
        .onChange(of: fitKey) { _, _ in fitSelected() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.returned() } } else if phase == .background { store.keepCopy() }
        }
    }

    // MARK: The ends and the time

    private var endpoints: some View {
        HStack(spacing: 12) {
            VStack(spacing: 4) {
                Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(Palette.accentInk)
                Rectangle().fill(.tertiary).frame(width: 2, height: 18)
                Image(systemName: "mappin").font(.system(size: 14)).foregroundStyle(Palette.pin)
            }
            VStack(spacing: 0) {
                endButton(.from, text: app.from?.name ?? "My location", placeholder: "Start", filled: app.from != nil || app.origin != nil)
                Divider()
                endButton(.to, text: app.to?.name, placeholder: "Destination", filled: app.to != nil)
            }
            Button {
                let old = app.origin
                app.from = app.to
                app.to = old
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(Palette.accentInk)
            }
            .buttonStyle(.plain)
            .disabled(app.to == nil)
            .accessibilityLabel("Swap start and destination")
        }
        .padding(.vertical, 4)
    }

    private func endButton(_ end: TripEnd, text: String?, placeholder: String, filled: Bool) -> some View {
        Button { editing = end } label: {
            HStack {
                Text(text ?? placeholder)
                    .foregroundStyle(filled ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(end == .from ? "Start: \(text ?? placeholder)" : "Destination: \(text ?? placeholder)")
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { showTime = true } label: {
                    Label(store.query.title, systemImage: "clock")
                }
                .buttonStyle(ChipStyle(on: !store.query.isNow))
                Button {
                    settings.settings.lessOutside.toggle()
                    store.plan()
                } label: {
                    Label("Less outside", systemImage: "cloud.sun")
                }
                .buttonStyle(ChipStyle(on: settings.settings.lessOutside))
                .accessibilityAddTraits(settings.settings.lessOutside ? .isSelected : [])
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
    }

    // MARK: The journeys

    @ViewBuilder private var results: some View {
        if store.canEarlier {
            moreButton("Earlier", symbol: "chevron.up", earlier: true)
        }
        ForEach(store.journeys) { j in
            row(j)
        }
        if store.canLater {
            moreButton("Later", symbol: "chevron.down", earlier: false)
        }
        if let walk = store.walkOnly {
            Section("On foot") { row(walk) }
        }
    }

    private func row(_ j: Journey) -> some View {
        Button {
            store.select(j)
            app.open(.journeyDetail(j.id))
        } label: {
            JourneyRow(journey: j, extraChangeMin: settings.settings.extraChangeMin, showOutside: settings.settings.lessOutside)
        }
        .buttonStyle(.plain)
        .listRowBackground(store.selected?.id == j.id ? Palette.accent.opacity(0.12) : Color.clear)
    }

    private func moreButton(_ title: String, symbol: String, earlier: Bool) -> some View {
        Button {
            Task { await store.loadMore(earlier: earlier) }
        } label: {
            HStack {
                if store.loadingMore { ProgressView() } else { Image(systemName: symbol) }
                Text("\(title) journeys")
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(Palette.accentInk)
        }
        .buttonStyle(.plain)
        .disabled(store.loadingMore)
    }

    private func hint(_ title: String, detail: String, symbol: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            action()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowSeparator(.hidden)
    }

    /// What the map is fitted to once the journeys are in: the trip and the chosen journey's rides.
    private var fitKey: String? {
        store.phase == .loaded ? JourneyFit.key(trip: store.tripNumber, journey: store.selected) : nil
    }

    /// The map shows the chosen journey whole: for a new trip and for another journey, not for a refresh of the times
    /// and not while a step has the camera.
    private func fitSelected() {
        guard JourneyFit.shouldFit(last: fitted, key: fitKey, focused: store.focusedPart != nil), let j = store.selected else { return }
        fitted = fitKey
        JourneyMapLayer.fit(j, app: app)
    }
}

/// A rounded chip: filled in the accent where it is on.
struct ChipStyle: ButtonStyle {
    var on = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(on ? Color.white : Palette.accentInk)
            .background(on ? Palette.accent : Palette.accent.opacity(0.12), in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
