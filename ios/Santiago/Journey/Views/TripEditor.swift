import SwiftUI

/// The trip on its card at the top of the screen (src/app/trip-ends.ts): where from, by which stop, where to, and under it when,
/// the stop on the way and the options. Every change plans again. What it opens is presented by the sheet (`TripSheets`).
///
/// On the timetable's page the ends are on a card, and what is under them are chips.
struct TripEditor: View {
    var isPage = false
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(\.page) private var page
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dynamicTypeSize) private var size

    /// The settings when Settings was opened from here.
    @State private var before: JourneyStore.PlanSettings?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isPage {
                ends.padding(.vertical, 6).background(Palette.quiet, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            } else {
                ends
            }
            choices
        }
        #if DEBUG
        .onAppear {
            switch JourneyScenes.sheet {
            case .time: app.tripSheet = .time
            case .options: app.tripSheet = .options
            case .pick(let end, _): app.tripSheet = .end(end)
            case nil: break
            }
        }
        #endif
        .onChange(of: store.join?.needsStart == true, initial: true) { was, asks in
            if asks { if store.asksForStart() { app.tripSheet = .end(.from) } } else if was, app.tripSheet == .end(.from) { app.tripSheet = nil }
        }
        .onChange(of: app.showSettings) { _, shown in
            guard app.page == page else { return } // (the timetable of a page that is not on show asks for nothing)
            // (what is changed in Settings counts for the journeys on show)
            if shown { before = store.planSettings } else if let was = before {
                before = nil
                if was != store.planSettings, app.to != nil { app.planTripAgain() }
            }
        }
    }

    // MARK: The ends

    private var ends: some View {
        HStack(spacing: 6) {
            rows
            swapButton
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .animation(.snappy(duration: 0.25), value: store.via == nil)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            row(.from, name: app.from?.shownName ?? String(localized: "Your location"), isPlaceholder: app.origin == nil)
            line
            if let via = store.via {
                row(.via, name: via.place.title, isPlaceholder: false, clear: { Haptics.play(.select); store.via = nil; app.planTripAgain() })
                line
            }
            row(.to, name: app.to?.shownName ?? String(localized: "Where to?"), isPlaceholder: app.to == nil, clear: app.to == nil ? nil : { clear() })
        }
    }

    private var swapButton: some View {
        let isOff = app.to == nil || app.origin == nil
        return Button(action: swap) {
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 16, weight: .medium)).foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.fill.quaternary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressFade())
        .disabled(isOff)
        .opacity(isOff ? 0.4 : 1)
        .accessibilityLabel("Swap start and destination")
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5).padding(.leading, 34) }

    /// One end: it opens the search; the small ✕ at its end empties it.
    private func row(_ end: TripEnd, name: String, isPlaceholder: Bool, clear: (() -> Void)? = nil) -> some View {
        let weight: Font.Weight = end == .to && !isPlaceholder ? .semibold : .regular
        return HStack(spacing: 0) {
            Button { app.tripSheet = .end(end) } label: {
                HStack(spacing: 12) {
                    mark(end).frame(width: 22)
                    Text(verbatim: name).font(.body.weight(weight)).foregroundStyle(isPlaceholder ? Color.secondary : Color.primary)
                        .lineLimit(size.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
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
            if let clear {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.tertiary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(end == .via ? "Remove the via stop" : "Clear the destination")
            }
        }
    }

    /// Santiago's pins: the outlined one for the start, the filled one for the destination.
    @ViewBuilder private func mark(_ end: TripEnd) -> some View {
        switch end {
        case .from: SantiagoPin(isFilled: false).frame(width: 17, height: 22)
        case .via: Circle().strokeBorder(Color.secondary, lineWidth: 2.5).frame(width: 12, height: 12)
        case .to: SantiagoPin(isFilled: true).frame(width: 17, height: 22)
        }
    }

    private func clear() {
        app.to = nil
        app.showJourneyList()
        store.clear()
        app.tripSheet = .end(.to)
    }

    private func swap() {
        Haptics.play(.swap)
        let start = app.origin
        // (where the traveller was when it became the destination is not where they start from now)
        app.from = app.to?.kind == .currentLocation && app.location.location != nil ? nil : app.to
        app.to = start
        app.planTripAgain()
    }

    // MARK: Under them

    /// "Leave now ⌄ · + Via · Options": plain words.
    private var choices: some View {
        WrapLayout(spacing: isPage ? 8 : 0, lineSpacing: isPage ? 8 : 0) {
            word(Text(verbatim: store.query.title), isOpening: true) { app.tripSheet = .time }
                .accessibilityLabel(Text("Change the time: \(store.query.title)"))
            if let via = store.via {
                word(Text(verbatim: JourneyVia.stayText(via.stayS, chip: true)), isOpening: true) { app.tripSheet = .options }
                    .accessibilityLabel("Minimum stay at the via stop")
                    .accessibilityValue(Text(verbatim: JourneyVia.stayText(via.stayS)))
            } else if app.to != nil, store.features.contains("via"), store.join == nil {
                word(Text("Via"), symbol: "plus") { app.tripSheet = .end(.via) }
                    .accessibilityLabel("Add a via stop")
            }
            word(Text("Options")) { app.tripSheet = .options }
                .accessibilityHint("Walking and accessibility")
        }
        .padding(.horizontal, isPage ? 0 : 8)
        .padding(.top, isPage ? 12 : 0)
    }

    @ViewBuilder private func word(_ text: Text, symbol: String? = nil, isOpening: Bool = false, action: @escaping () -> Void) -> some View {
        let label = HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            text.lineLimit(1).contentTransition(.numericText())
            if isOpening { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
        }
        if isPage {
            Button(action: action) { label }.buttonStyle(.chip())
        } else {
            Button(action: action) {
                label
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accentInk)
                    .padding(.horizontal, 7)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
        }
    }
}

/// Santiago's pin (index.html `.pin-shape`): a drop with a round eye.
struct SantiagoPin: View {
    var isFilled = true

    var body: some View {
        ZStack {
            if isFilled {
                Drop().fill(Palette.ink, style: FillStyle(eoFill: true))
            } else {
                Drop(hasEye: false).stroke(Palette.ink, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                GeometryReader { g in Circle().fill(Palette.ink).frame(width: g.size.width * 0.3).position(x: g.size.width / 2, y: g.size.width / 2) }
            }
        }
        .accessibilityHidden(true)
    }

    private struct Drop: Shape {
        var hasEye = true

        func path(in r: CGRect) -> Path {
            let w = r.width / 2, c = CGPoint(x: r.midX, y: r.minY + w)
            var p = Path()
            p.addArc(center: c, radius: w, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addCurve(to: CGPoint(x: c.x, y: r.maxY), control1: CGPoint(x: r.maxX, y: c.y + w * 0.7), control2: CGPoint(x: c.x + w * 0.35, y: r.maxY - w * 0.35))
            p.addCurve(to: CGPoint(x: r.minX, y: c.y), control1: CGPoint(x: c.x - w * 0.35, y: r.maxY - w * 0.35), control2: CGPoint(x: r.minX, y: c.y + w * 0.7))
            p.closeSubpath()
            if hasEye { p.addEllipse(in: CGRect(x: c.x - w * 0.36, y: c.y - w * 0.36, width: w * 0.72, height: w * 0.72)) }
            return p
        }
    }
}

/// What the trip's card opens, over the page or over the map's sheet, whichever is on top (App/Shell/Covers.swift).
struct TripSheets: ViewModifier {
    var isOn = true
    var gone: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    /// Settings, asked for in the options: opened once they have gone.
    @State private var wantsSettings = false

    func body(content: Content) -> some View {
        content
            // (asked again once the network is back or the engine answers, while it has not said)
            .task(id: "\(store.isOnline)|\(store.features.isEmpty ? store.answers : 0)") { await store.askFeatures() }
            .sheet(item: Bindable(app).tripSheet.only(isOn), onDismiss: {
                if wantsSettings { wantsSettings = false; app.openSettings(at: .access) }
                gone()
            }) { sheet in
                switch sheet {
                case .end(let end):
                    PlacePicker(end: end, stationsOnly: end == .via && !store.features.contains("via_place"), asksForStart: store.join?.needsStart == true) { pick(end, $0) }
                case .time:
                    JourneyTimeSheet(query: store.query, meta: app.kante.knownMeta, journey: store.timeline) { Haptics.play(.select); store.query = $0; app.planTripAgain() }
                case .options:
                    TripOptionsSheet { wantsSettings = true; app.tripSheet = nil }
                }
            }
    }

    private func pick(_ end: TripEnd, _ place: AppPlace?) {
        Haptics.play(.select)
        switch end {
        case .from:
            if let place { guard search.fill(start: true, with: place) else { return } } else { app.from = nil }
            store.startPicked()
        case .to: guard let place, search.fill(start: false, with: place) else { return }
        case .via: store.via = place.map { JourneyVia(place: JourneyEnd($0), stayS: store.via?.stayS ?? 0) }
        }
        app.planTripAgain()
    }
}

/// The trip's options: the stay at the stop on the way, less outside, and the way to the walking settings.
private struct TripOptionsSheet: View {
    let openSettings: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GroupedList {
                if let via = store.via {
                    Section {
                        Picker("Minimum stay at the via stop", selection: Binding(get: { store.via?.stayS ?? 0 }, set: { Haptics.play(.select); store.via?.stayS = $0; app.planTripAgain() })) {
                            ForEach(JourneyVia.stays(with: via.stayS), id: \.self) { Text(verbatim: JourneyVia.stayText($0)).tag($0) }
                        }
                    } header: { Text(verbatim: via.place.title).textCase(nil) }
                }
                Section {
                    Toggle("Less outside", isOn: Binding(get: { settings.settings.lessOutside }, set: {
                        settings.settings.lessOutside = $0
                        if app.to != nil { app.planTripAgain() }
                    }))
                    Button(action: openSettings) {
                        HStack {
                            Text("Walking and accessibility").foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressFade())
                }
            }
            .navigationTitle(Text("Options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

extension AppModel {
    /// The trip's card changed what is asked for: the journeys again, from their list.
    func planTripAgain() {
        showJourneyList()
        journeys.plan()
    }

    /// From a journey back to the list it is of.
    func showJourneyList() {
        guard case .journeyDetail = path.last else { return }
        path.removeAll { if case .journeyDetail = $0 { true } else { false } }
        if path.last != .journeys { path.append(.journeys) }
    }
}
