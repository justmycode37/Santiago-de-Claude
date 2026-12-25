import SwiftUI

/// Something Explore suggests, opened: its photo at the head, grown out of the one that was tapped, then what one has to know, the way on to
/// everything else, and "Directions", which plans the journey that was promised.
struct SuggestionScreen: View {
    let suggestion: Suggestion
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.photoZoom) private var zoom
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var data = ExploreData()
    @State private var now = AppClock.now
    @State private var isUnderClock = true
    private let gallery = ExploreGallery.shared

    private var pick: ExplorePhotos.Pick? { gallery.photos.picks(for: [suggestion], now: now, missing: gallery.missing)[suggestion.id] }
    /// As it is now: the time to leave may have gone by while one reads.
    private var current: Suggestion {
        var s = suggestion
        if let t = s.travel, t.isGone(now) { s.travel = t.withoutTime }
        return s
    }

    var body: some View {
        GeometryReader { g in
            let safe = g.safeAreaInsets, height = min((g.size.height + safe.top + safe.bottom) * 0.56, 520)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    PhotoPoster(photo: pick?.photo, clock: safe.top, meetsClock: true) {
                        SuggestionWords(suggestion: suggestion, line: ExploreText.line(suggestion, pick, data: data, now: now), size: 40, room: height - safe.top - 16, hasPromise: false)
                            .padding(.horizontal, 20).padding(.bottom, 24)
                    }
                    .frame(height: height)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > 40 } action: { isUnderClock = $0 }
                    facts.padding(.horizontal, 20)
                    more.padding(.horizontal, 20)
                    credits.padding(.horizontal, 20)
                }
                .padding(.top, -safe.top)
                .padding(.bottom, 32)
            }
            .softEdges()
            .scrollEdgeEffectHidden(isUnderClock, for: .top)
            .safeAreaBar(edge: .bottom, spacing: 0) { FootBar(title: "Directions") { plan() } others: {} }
        }
        .navigationTitle(Text(verbatim: ExploreText.name(suggestion)))
        .toolbarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { Text(verbatim: isUnderClock ? "" : ExploreText.name(suggestion)).font(.headline).lineLimit(1).accessibilityHidden(true) } }
        .toolbarBackgroundVisibility(isUnderClock ? .hidden : .automatic, for: .navigationBar)
        .toolbarColorScheme(isUnderClock ? .dark : nil, for: .navigationBar)
        .modifier(ZoomIn(id: suggestion.id, zoom: still ? nil : zoom))
        .onChange(of: isUnderClock, initial: true) { app.photoTop.card = isUnderClock }
        .task { data = await ExploreData.bundled.value }
        .task { while !Task.isCancelled { now = AppClock.now; try? await Task.sleep(for: .seconds(20)) } }
        .task { await gallery.load() }
    }

    // MARK: What one has to know

    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let promise = ExploreText.promise(current) {
                Text(verbatim: promise.leave.map { leave in current.day.map { "\(ExploreText.when($0, now: now)), \(leave)" } ?? leave } ?? NumberUnit.tied(promise.there)).font(.title2.bold()).monospacedDigit()
                if promise.leave != nil, case .takes(let minutes, _, let mode, _)? = current.travel {
                    Text(verbatim: NumberUnit.tied(ExploreText.way(minutes, by: mode))).foregroundStyle(.secondary)
                }
            }
            PartsText(NumberUnit.tied(ExploreText.facts(suggestion, now: now))).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var more: some View {
        Button { app.open(suggestion, in: data) } label: {
            HStack(spacing: 12) {
                Image(systemName: suggestion.kind.symbol).font(.title3).frame(width: 28).accessibilityHidden(true)
                Text(moreTitle).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 56)
            .background(Palette.quiet, in: .rect(cornerRadius: 22, style: .continuous))
            .contentShape(.rect(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressFade())
    }

    private var moreTitle: LocalizedStringKey {
        switch suggestion.kind {
        case .ski: "Lifts and runs on the map"
        case .bike: "Trails on the map"
        case .hike: "The hike on the map"
        case .event: "All about the event"
        case .trip: "All about this place"
        }
    }

    private var credits: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let pick, let page = pick.photo.page {
                Link(destination: page) {
                    Text(pick.isOfPlace ? "Photo: \(pick.photo.credit)" : "Example photo: \(pick.photo.credit)").multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint("Opens in the browser")
            }
            if suggestion.kind != .event { Text(verbatim: ExploreText.attribution) }
        }
        .font(.caption).foregroundStyle(.secondary).tint(.secondary)
    }

    // MARK: On from here

    private func plan() {
        let place = suggestion.kind == .trip ? data.trips.first { $0.id == suggestion.key }?.place : nil
        search.planFromHere(to: place ?? AppPlace(id: suggestion.id, name: suggestion.name, coordinate: suggestion.at.coordinate, kind: suggestion.kind == .event ? .event : .poi, symbol: suggestion.kind.symbol),
                            at: query)
    }

    /// The very journey that was promised, else what the promise was asked with.
    private var query: JourneyTimeQuery {
        if case .takes(_, _, _?, let leave?)? = current.travel { return JourneyTimeQuery(date: leave) }
        return suggestion.query(leaving: suggestion.day, now: AppClock.now)
    }
}

private struct ZoomIn: ViewModifier {
    let id: String
    let zoom: Namespace.ID?

    func body(content: Content) -> some View {
        if let zoom { content.navigationTransition(.zoom(sourceID: id, in: zoom)) } else { content }
    }
}

extension AppModel {
    /// Everything there is on what was suggested: the ski area and the hike over the map, the place, the event.
    func open(_ s: Suggestion, in data: ExploreData) {
        switch s.kind {
        case .event: open(.event(s.key))
        case .ski: open(.outdoor(.area(.ski, s.key)))
        case .bike: open(.outdoor(.area(.mtb, s.key)))
        case .hike: open(.outdoor(.hike("s:" + s.key)))
        case .trip: if let t = data.trips.first(where: { $0.id == s.key }) { open(.place(t.place)) }
        }
    }
}
