import SwiftUI

/// Something Explore suggests, opened: its photo at the head, grown out of the one that was tapped, then what one has to know, the way on to
/// everything else, and "Directions", which plans the journey that was promised. For a ski area "Plan a ski day" too, which finds its own times.
struct SuggestionScreen: View {
    let suggestion: Suggestion
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.photoZoom) private var zoom
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var data = ExploreData()
    @State private var now = AppClock.now
    @State private var opened = AppClock.now
    @State private var isUnderClock = true
    private let gallery = ExploreGallery.shared

    /// The photo's last points, in which it goes over into the page.
    nonisolated private static let softEnd: CGFloat = 92

    private var pick: ExplorePhotos.Pick? { gallery.picks(for: [suggestion], now: now)[suggestion.id] }
    /// As it is now: the time to leave may have gone by while one reads.
    private var current: Suggestion {
        var s = suggestion
        if let t = s.travel, t.isGone(now) { s.travel = t.withoutTime }
        return s
    }

    var body: some View {
        GeometryReader { g in
            let safe = g.safeAreaInsets, height = min((g.size.height + safe.top + safe.bottom) * 0.6, 560)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    PhotoPoster(
                        photo: pick?.photo,
                        next: pick?.next,
                        tone: pick?.tone,
                        look: suggestion.plainLook,
                        clock: safe.top,
                        meetsClock: true,
                        softEnd: Self.softEnd
                    ) {
                        SuggestionWords(
                            suggestion: suggestion,
                            line: ExploreText.line(suggestion, pick, data: data, now: now),
                            size: 40,
                            room: height - safe.top - Self.softEnd - 8,
                            hasPromise: false
                        )
                        .padding(.horizontal, 20).padding(.bottom, Self.softEnd + 4)
                    }
                    .frame(height: height)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > 40 + Self.softEnd * 0.6 } action: {
                        isUnderClock = $0
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        credit
                        facts
                    }
                    .padding(.horizontal, 20).padding(.top, -20)
                    VStack(spacing: 10) {
                        // (two buttons in very large text would lie over half the page: one stays at its foot)
                        if suggestion.kind == .ski, typeSize.isAccessibilitySize { row(
                            "Plan a ski day",
                            symbol: "calendar",
                            action: planSkiDay
                        ) }
                        row(moreTitle, symbol: suggestion.kind.symbol) { app.open(suggestion, in: data) }
                    }
                    .padding(.horizontal, 20)
                    if suggestion
                        .kind !=
                        .event
                    {
                        OutdoorAttribution(text: suggestion.kind == .hike ? Wanderland.attribution : ExploreText
                            .attribution).padding(
                            .horizontal,
                            20
                        )
                    }
                }
                .padding(.top, -safe.top)
                .padding(.bottom, 32)
            }
            .sceneScroll()
            .softEdges()
            .scrollEdgeEffectHidden(isUnderClock, for: .top)
            .footBar(hasPhotos: true) {
                FootBar(title: "Directions", stacks: suggestion.kind == .ski) { plan() } others: {
                    if suggestion.kind == .ski, !typeSize.isAccessibilitySize { skiDay }
                }
            }
        }
        .navigationTitle(Text(verbatim: ExploreText.name(suggestion)))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(verbatim: isUnderClock ? "" : ExploreText.name(suggestion)).font(.headline).lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
        .toolbarBackgroundVisibility(isUnderClock ? .hidden : .automatic, for: .navigationBar)
        .modifier(ZoomIn(id: suggestion.id, zoom: still ? nil : zoom))
        .onChange(of: isUnderClock, initial: true) { app.photoTop.card = isUnderClock }
        .task { data = await ExploreData.bundled.value }
        .task { while !Task.isCancelled { now = AppClock.now; try? await Task.sleep(for: .seconds(20)) } }
        .task { await gallery.load() }
        .onChange(of: now) { close() }
    }

    /// It is for its day: today's goes at midnight, tomorrow's stays and is today's then. (What was opened from it, a journey after midnight, stays; then it closes when one comes back to it.)
    private func close() {
        guard ExploreText.isOver(suggestion, opened: opened, now: now),
              case .suggestion(let s)? = app.paths[.explore].last, s.id == suggestion.id else { return }
        app.paths[.explore].removeLast()
    }

    // MARK: What one has to know

    private var hike: ExploreData
        .Hike? { suggestion.kind == .hike ? data.hikes.first { $0.id == suggestion.key } : nil }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let promise = ExploreText.promise(current, now: now) {
                Text(verbatim: NumberUnit.tied(ExploreText.headline(promise, of: current, now: now)))
                    .font(.title2.bold()).monospacedDigit()
                if promise.leave != nil, case .takes(let minutes, _, let mode, _)? = current.travel {
                    Text(verbatim: NumberUnit.tied(ExploreText.way(minutes, by: mode))).foregroundStyle(.secondary)
                }
            }
            PartsText(NumberUnit.tied(ExploreText.facts(suggestion, now: now))).foregroundStyle(.secondary)
            // (exactly from where to where, as its name may leave that out)
            if let hike, hike.title != suggestion.name { Text(verbatim: hike.title).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).rowSymbol()
                Text(title).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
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

    /// Whose photo it is, right under it: at rest one reads it without scrolling.
    @ViewBuilder private var credit: some View {
        if let pick, let photo = pick.photo, let page = photo.page {
            Link(destination: page) {
                Text(pick.isOfPlace ? "Photo: \(photo.credit)" : "Example photo: \(photo.credit)").font(.caption)
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("Opens in the browser")
        }
    }

    // MARK: On from here

    private var skiDay: some View {
        Button(action: planSkiDay) {
            Text("Plan a ski day").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.feltGlass).buttonBorderShape(.capsule).controlSize(.large).foregroundStyle(.primary)
    }

    private func planSkiDay() {
        // (one for Saturday is planned for Saturday)
        if let day = suggestion.otherDay(AppClock.now) { outdoors.skiDay(suggestion.key)?.be(on: day) }
        app.open(.outdoor(.skiDay(suggestion.key)))
    }

    private func plan() {
        let place = suggestion.kind == .trip ? data.trips.first { $0.id == suggestion.key }?.place : nil
        search.planFromHere(
            to: place ?? AppPlace(
                id: suggestion.id,
                name: hike?.from ?? suggestion.name,
                coordinate: suggestion.at.coordinate,
                kind: suggestion.kind == .event ? .event : .poi,
                symbol: suggestion.kind.symbol
            ),
            at: suggestion.directions(now: AppClock.now)
        )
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
