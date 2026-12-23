import SwiftUI

/// The trip at the top of the journeys (src/app/trip-ends.ts): where from, by which stop, where to, and under it when, the stay
/// at the via, less outside and the options for walking. Every change plans again.
struct TripEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SettingsStore.self) private var settings

    /// What the engine can do, once it has said so: a via, and any place as one.
    @State private var features: Set<String> = []
    /// The settings when Settings was opened from here.
    @State private var before: Kante_V1_PlanOptions?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ends
            chips
        }
        #if DEBUG
        .onAppear {
            switch JourneyScenes.sheet {
            case .time: app.tripSheet = .time
            case .pick(let end, _): app.tripSheet = .end(end)
            case nil: break
            }
        }
        #endif
        // (asked again once the network is back or the engine answers, while it has not said)
        .task(id: "\(store.isOnline)|\(features.isEmpty ? store.answers : 0)") { if features.isEmpty, let meta = await app.kante.ready() { features = Set(meta.features) } }
        .onChange(of: store.join?.needsStart == true, initial: true) { was, asks in
            if asks { if store.asksForStart() { app.tripSheet = .end(.from) } } else if was, app.tripSheet == .end(.from) { app.tripSheet = nil }
        }
        .onChange(of: app.showSettings) { _, shown in
            // (what is changed in Settings counts for the journeys on show)
            if shown { before = settings.settings.planOptions } else if let was = before {
                before = nil
                if was != settings.settings.planOptions, app.to != nil { store.plan() }
            }
        }
        .sensoryFeedback(.selection, trigger: store.query)
    }

    // MARK: The ends

    private var ends: some View {
        HStack(spacing: 4) {
            VStack(spacing: 0) {
                row(.from, name: app.from?.shownName ?? String(localized: "Your location"), isPlaceholder: app.origin == nil) {
                    Image(systemName: app.from == nil ? "location" : "circle").foregroundStyle(.secondary)
                }
                line
                if let via = store.via {
                    row(.via, name: via.place.title, isPlaceholder: false) { Image(systemName: "smallcircle.filled.circle").foregroundStyle(.secondary) }
                        .overlay(alignment: .trailing) {
                            Button { store.via = nil; store.plan() } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove the via stop")
                        }
                    line
                }
                row(.to, name: app.to?.shownName ?? String(localized: "Where to?"), isPlaceholder: app.to == nil) {
                    Image(systemName: "mappin").foregroundStyle(.secondary)
                }
            }
            Button(action: swap) {
                Image(systemName: "arrow.up.arrow.down").font(.body.weight(.semibold)).foregroundStyle(Palette.accentInk).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .disabled(app.to == nil || app.origin == nil)
            .accessibilityLabel("Swap start and destination")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .animation(.snappy(duration: 0.25), value: store.via == nil)
    }

    private var line: some View { Divider().padding(.leading, 34) }

    private func row(_ end: TripEnd, name: String, isPlaceholder: Bool, @ViewBuilder icon: () -> some View) -> some View {
        Button { app.tripSheet = .end(end) } label: {
            HStack(spacing: 10) {
                icon().font(.body).frame(width: 24)
                Text(verbatim: name).foregroundStyle(isPlaceholder ? .secondary : .primary).lineLimit(1)
                Spacer(minLength: end == .via ? 40 : 0)
            }
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(end == .from ? "Start" : end == .via ? "Via stop" : "Destination")
        .accessibilityValue(Text(verbatim: name))
        .accessibilityHint("Opens the search")
        .accessibilityAddTraits(.isButton)
    }

    private func swap() {
        let start = app.origin
        // (where the traveller was when it became the destination is not where they start from now)
        app.from = app.to?.kind == .currentLocation && app.location.location != nil ? nil : app.to
        app.to = start
        store.plan()
    }

    // MARK: The chips

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { app.tripSheet = .time } label: { choice(Text(verbatim: store.query.title), symbol: "clock") }
                    .buttonStyle(.chip(on: !store.query.isNow))
                    .accessibilityLabel(Text("Change the time: \(store.query.title)"))
                if store.via != nil { stay } else if app.to != nil, features.contains("via"), store.join == nil {
                    Button { app.tripSheet = .end(.via) } label: { Label("Via", systemImage: "plus") }
                        .buttonStyle(.chip())
                        .accessibilityLabel("Add a via stop")
                }
                Button {
                    settings.settings.lessOutside.toggle()
                    if app.to != nil { store.plan() }
                } label: { Label("Less outside", systemImage: "umbrella") }
                    .buttonStyle(.chip(on: settings.settings.lessOutside))
                    .accessibilityAddTraits(settings.settings.lessOutside ? .isSelected : [])
                Button { app.openSettings(at: .access) } label: { Label("Options", systemImage: "slider.horizontal.3") }
                    .buttonStyle(.chip())
                    .accessibilityHint("Walking and accessibility")
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 8)
    }

    private var stay: some View {
        Menu {
            Picker("Minimum stay at the via stop", selection: Binding(get: { store.via?.stayS ?? 0 }, set: { store.via?.stayS = $0; store.plan() })) {
                ForEach(JourneyVia.stays(with: store.via?.stayS), id: \.self) { Text(verbatim: JourneyVia.stayText($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            choice(Text(verbatim: JourneyVia.stayText(store.via?.stayS ?? 0, chip: true)), symbol: "hourglass")
        }
        .menuStyle(.button)
        .buttonStyle(.chip(on: (store.via?.stayS ?? 0) > 0))
        .accessibilityLabel("Minimum stay at the via stop")
        .accessibilityValue(Text(verbatim: JourneyVia.stayText(store.via?.stayS ?? 0)))
    }

    /// A chip that opens a choice.
    private func choice(_ text: Text, symbol: String) -> some View {
        Label { HStack(spacing: 4) { text; Image(systemName: "chevron.down").imageScale(.small).opacity(0.7) } } icon: { Image(systemName: symbol) }
    }
}

/// What the trip's card opens, over the sheet that is already there (the screen can present only one).
struct TripSheets: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @State private var features: Set<String> = []

    func body(content: Content) -> some View {
        content
            .task(id: "\(store.isOnline)|\(features.isEmpty ? store.answers : 0)") { if features.isEmpty, let meta = await app.kante.ready() { features = Set(meta.features) } }
            .sheet(item: Bindable(app).tripSheet) { sheet in
                switch sheet {
                case .end(let end):
                    PlacePicker(end: end, stationsOnly: end == .via && !features.contains("via_place"), asksForStart: store.join?.needsStart == true) { pick(end, $0) }
                case .time:
                    JourneyTimeSheet(query: store.query, meta: app.kante.knownMeta, journey: store.timeline) { store.query = $0; store.plan() }
                }
            }
    }

    private func pick(_ end: TripEnd, _ place: AppPlace?) {
        switch end {
        case .from:
            app.from = place
            store.startPicked()
        case .to: app.to = place
        case .via: store.via = place.map { JourneyVia(place: JourneyEnd($0), stayS: store.via?.stayS ?? 0) }
        }
        store.plan()
    }
}
