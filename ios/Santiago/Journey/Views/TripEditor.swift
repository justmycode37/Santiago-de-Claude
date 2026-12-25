import SwiftUI

/// The trip on its card at the top of the screen (src/app/trip-ends.ts): where from, by which stops, where to, and under it when,
/// the stops on the way and the options. Every change plans again. What it opens is presented by the sheet (`TripSheets`).
///
/// The same on the timetable's page, where the ends are on a card, and on glass over the map (`TripCard`).
struct TripEditor: View {
    var isPage = false
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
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
        .animation(.snappy(duration: 0.25), value: store.vias.count)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            row(.from, name: app.from?.shownName ?? String(localized: "Your location"), isPlaceholder: app.originID == nil)
            line
            ForEach(store.viaRows) { v in
                row(.via(v.i), name: v.via.place.title, detail: store.vias.count > 1 ? JourneyVia.stayText(v.via.stayS, chip: true) : nil, isPlaceholder: false,
                    clear: { change { store.removeVia(at: v.i) } })
                    .modifier(ViaMoves(i: v.i, change: change))
                line
            }
            row(.to, name: app.to?.shownName ?? String(localized: "Where to?"), isPlaceholder: app.to == nil, clear: app.to == nil ? nil : { clear() })
        }
    }

    private func change(_ vias: () -> Void) {
        Haptics.play(.select)
        vias()
        app.planTripAgain()
    }

    private var swapButton: some View {
        let isOff = app.to == nil && app.from == nil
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
    private func row(_ end: TripEnd, name: String, detail: String? = nil, isPlaceholder: Bool, clear: (() -> Void)? = nil) -> some View {
        let weight: Font.Weight = end == .to && !isPlaceholder ? .semibold : .regular
        return HStack(spacing: 0) {
            Button { app.tripSheet = .end(end) } label: {
                HStack(spacing: 12) {
                    mark(end).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: name).font(.body.weight(weight)).foregroundStyle(isPlaceholder ? Color.secondary : Color.primary)
                            .lineLimit(size.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                        if let detail { Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, detail == nil ? 0 : 5)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(end == .from ? "Starting point" : end.isVia ? "Via stop" : "Destination")
            .accessibilityValue(Text(verbatim: [name, detail].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityHint("Opens the search")
            .accessibilityAddTraits(.isButton)
            .accessibilityActions { if case .via(let i) = end { moves(i) } }
            if let clear {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(end.isVia ? "Remove the via stop" : "Clear the destination")
                .accessibilityValue(Text(verbatim: end.isVia ? name : ""))
            }
        }
    }

    /// What VoiceOver can do with a stop on the way, among several: on its name, not on the ✕ beside it.
    @ViewBuilder private func moves(_ i: Int) -> some View {
        if i > 0 { Button("Move the via stop up") { change { store.moveVia(at: i, to: i - 1) } } }
        if i < store.vias.count - 1 { Button("Move the via stop down") { change { store.moveVia(at: i, to: i + 1) } } }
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
        switch search.swapEnds() {
        case .trip: app.planTripAgain()
        case .asksDestination: clear()
        case .sameSpot, nil: break
        }
    }

    // MARK: Under them

    /// "Leave now ⌄ · + Via · Options".
    private var choices: some View {
        WrapLayout(spacing: 8, lineSpacing: 8) {
            word(Text(verbatim: store.query.title), isOpening: true) { app.tripSheet = .time }
                .accessibilityLabel(Text("Change the time: \(store.query.title)"))
            if let via = store.via, via.more.isEmpty {
                word(Text(verbatim: JourneyVia.stayText(via.stayS, chip: true)), isOpening: true) { app.tripSheet = .options }
                    .accessibilityLabel("Minimum stay at the via stop")
                    .accessibilityValue(Text(verbatim: JourneyVia.stayText(via.stayS)))
            }
            if store.takesAnotherVia {
                word(Text("Via"), symbol: "plus") { app.tripSheet = .end(.via(store.vias.count)) }
                    .accessibilityLabel("Add a via stop")
            }
            word(Text("Options")) { app.tripSheet = .options }
                .accessibilityHint("Walking and accessibility")
        }
        .padding(.horizontal, isPage ? 0 : 14)
        .padding(.top, isPage ? 12 : 8)
    }

    private func word(_ text: Text, symbol: String? = nil, isOpening: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                text.lineLimit(1).contentTransition(.numericText())
                if isOpening { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
            }
        }
        .buttonStyle(.chip())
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
            .task(id: "\(store.isOnline)|\(store.answers)") { await store.askFeatures() }
            .sheet(item: Bindable(app).tripSheet.only(isOn), onDismiss: {
                if wantsSettings { wantsSettings = false; app.openSettings(at: .access) }
                gone()
            }) { sheet in
                switch sheet {
                case .end(let end):
                    PlacePicker(end: end, stationsOnly: end.isVia && !store.features.contains("via_place"), asksForStart: store.join?.needsStart == true) { pick(end, $0) }
                case .time:
                    JourneyTimeSheet(query: store.query, meta: app.kante.knownMeta, journey: store.timeline) { Haptics.play(.select); store.query = $0; app.planTripAgain() }
                case .options:
                    TripOptionsSheet { wantsSettings = true; app.tripSheet = nil }
                }
            }
    }

    private func pick(_ end: TripEnd, _ place: AppPlace?) {
        Haptics.play(.select)
        if search.set(end, to: place) { app.planTripAgain() }
    }
}

/// A stop on the way that is dragged to another's place on the trip's card: which one it is goes with it, and it stays within the app.
private nonisolated struct ViaDrag: Codable, Transferable {
    var i: Int
    var title: String
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .json).visibility(.ownProcess) }
}

/// One of several stops on the way: held, it is dragged to another's place, or moved from its menu; with VoiceOver by its actions (`moves`).
private struct ViaMoves: ViewModifier {
    let i: Int
    let change: (() -> Void) -> Void
    @Environment(JourneyStore.self) private var store
    @State private var isTarget = false

    func body(content: Content) -> some View {
        let last = store.vias.count - 1
        if last < 1 { content } else {
            content
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary).opacity(isTarget ? 1 : 0))
                .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                .draggable(ViaDrag(i: i, title: store.vias.indices.contains(i) ? store.vias[i].place.title : ""))
                .dropDestination(for: ViaDrag.self) { drags, _ in
                    // (the list may have changed under the finger)
                    guard let d = drags.first, d.i != i, store.vias.indices.contains(d.i), store.vias[d.i].place.title == d.title else { return false }
                    change { store.moveVia(at: d.i, to: i) }
                    return true
                } isTargeted: { isTarget = $0 }
                .contextMenu {
                    if i > 0 { Button("Move up", systemImage: "arrow.up") { change { store.moveVia(at: i, to: i - 1) } } }
                    if i < last { Button("Move down", systemImage: "arrow.down") { change { store.moveVia(at: i, to: i + 1) } } }
                    Button("Remove", systemImage: "trash", role: .destructive) { change { store.removeVia(at: i) } }
                }
        }
    }
}

/// The trip's options: the stops on the way with the stay at each, less outside, and the way to the walking settings.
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
                    if via.more.isEmpty {
                        Section { stay(at: 0, of: via, Text("Minimum stay at the via stop")) } header: { Text(verbatim: via.place.title).textCase(nil) }
                    } else {
                        Section {
                            ForEach(store.viaRows) { v in
                                stay(at: v.i, of: v.via, Text(verbatim: v.via.place.title))
                                    .accessibilityLabel(Text(verbatim: v.via.place.title))
                                    .accessibilityHint("Minimum stay at the via stop")
                                    .accessibilityActions {
                                        if v.i > 0 { Button("Move the via stop up") { change { store.moveVia(at: v.i, to: v.i - 1) } } }
                                        if v.i < store.vias.count - 1 { Button("Move the via stop down") { change { store.moveVia(at: v.i, to: v.i + 1) } } }
                                    }
                            }
                            .onMove { from, to in change { store.moveVias(from, to: to) } }
                            .onDelete { at in change { at.sorted(by: >).forEach(store.removeVia) } }
                        } header: { Text("Via stops").textCase(nil) } footer: { Text("Hold a stop and drag it to change the order.") }
                    }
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

    private func change(_ vias: () -> Void) {
        Haptics.play(.select)
        vias()
        app.planTripAgain()
    }

    private func stay(at i: Int, of via: JourneyVia, _ label: Text) -> some View {
        let others = store.vias.reduce(0) { $0 + $1.stayS } - via.stayS
        return Picker(selection: Binding(get: { store.vias.indices.contains(i) ? store.vias[i].stayS : 0 }, set: { s in change { store.setStay(s, at: i) } })) {
            ForEach(JourneyVia.stays(with: via.stayS, room: JourneyVia.longestStay - others), id: \.self) { Text(verbatim: JourneyVia.stayText($0)).tag($0) }
        } label: { label }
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
