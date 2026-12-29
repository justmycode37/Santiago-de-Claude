import SwiftUI

/// Everything of a kind, the nearest first, with a search.
struct ExploreListScreen: View {
    let list: ExploreList
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var settings
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.dismiss) private var dismiss
    @Environment(\.page) private var page
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene // (back in front on another day it is made anew)
    @State private var query = ""
    /// Hikes and day trips free of barriers only; at first as the settings say.
    @State private var isBarrierFree: Bool?
    @State private var rows: [ExploreRow] = []
    /// Of the ski areas for a day the best, over all of them.
    @State private var best: [ExploreRow] = []
    @State private var isReady = false
    private let gallery = ExploreGallery.shared

    var body: some View {
        List {
            // (while one searches the results are what counts)
            if query.isEmpty, list != .skiDay, let photo = gallery.photos.ofKind(
                [list.photoKind],
                AppClock.now,
                turn: 1,
                missing: gallery.shelf.missing
            ) {
                PhotoPoster(photo: photo) { EmptyView() }.aspectRatio(16 / 9, contentMode: .fit).clipShape(.rect(
                    cornerRadius: 26,
                    style: .continuous
                )).plain()
            }
            if list == .skiDay,
               query
                   .isEmpty
            {
                Text("Where to go up, when to leave, the last way home").foregroundStyle(.secondary).wholeText().plain()
            }
            if list == .hikes || list == .trips {
                Button { isBarrierFree = !free } label: { Text("Barrier-free") }
                    .buttonStyle(.chip(on: free))
                    .accessibilityAddTraits(free ? .isSelected : [])
                    .haptic(.select, trigger: free)
                    .plain()
            }
            if list == .hikes, query.isEmpty, !outdoors.hikes.yours.isEmpty {
                Section {
                    ForEach(outdoors.hikes.yours) { h in
                        row(ExploreRow(id: h.id, title: h.row.name, line: h.line, km: nil, place: nil))
                    }
                } header: { heading("Your hikes") }
            }
            if query.isEmpty,
               !best.isEmpty { Section { ForEach(best, content: row) } header: { heading("Worth a day") } }
            if !rows.isEmpty {
                Section { ForEach(rows, content: row) } header: { heading("Nearest first") } footer: { footer }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .softEdges()
        .overlay {
            if isReady, rows.isEmpty { if query.isEmpty { ContentUnavailableView(
                "Nothing here",
                systemImage: "magnifyingglass"
            ) } else { ContentUnavailableView.search(text: query) } }
        }
        .navigationTitle(Text(list.title))
        // (small: under a page without a bar a large one lies over the search field, now and then)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // (the first in the map's sheet has nothing to go back to)
            if page == .map, app.mapPath.first == .explore(list) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { app.paths[.map].removeAll { $0 == .explore(list) } }
                }
            }
            if list == .hikes {
                ToolbarItem(placement: .primaryAction) {
                    Button { app.page = .map; app.open(.outdoor(.hikes)) } label: { Image(systemName: "map") }
                        .tint(.primary).accessibilityLabel("On the map")
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(list.prompt))
        .task { await gallery.load(); gallery.retry() }
        .task(id: Question(
            query: query,
            isBarrierFree: free,
            isActive: scene == .active,
            day: SwissTime.calendar.startOfDay(for: AppClock.now)
        )) { await fill() }
        .onChange(of: isOn) { _, isOn in if !isOn { dismiss() } } // (its add-on was switched off meanwhile)
    }

    private struct Question: Equatable { var query: String, isBarrierFree: Bool, isActive: Bool, day: Date }
    private var free: Bool { isBarrierFree ?? settings.settings.effective.stepFree }
    private var isOn: Bool {
        switch list {
        case .ski, .skiDay: addons.isEnabled(.ski)
        case .mtb: addons.isEnabled(.mtb)
        case .hikes: addons.isEnabled(.hiking)
        case .trips: true
        }
    }

    private func fill() async {
        #if DEBUG
            if let fixed = ExploreScenes.standIn { (rows, isReady) = (fixed, true); return }
        #endif
        let data = await ExploreData.bundled.value
        let found = await ExploreRow.find(list, in: data, query: query, isBarrierFree: free, here: SportPoint(app.here))
        let worth = list == .skiDay ? await ExploreRow.worthADay(in: data, here: SportPoint(app.here)) : []
        guard !Task.isCancelled else { return }
        withAnimation(isReady ? .snappy : nil) { (rows, best) = (found, worth) }
        isReady = true
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        // (the colour itself: `.secondary` of a header, grey already, is too pale to read)
        Text(title).font(.subheadline).foregroundStyle(Color.secondary).textCase(nil).listRowInsets(EdgeInsets(
            top: 12,
            leading: 20,
            bottom: 4,
            trailing: 20
        ))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if list == .hikes,
               let note = ExploreText
                   .snow(AppClock.now) { Text(verbatim: note).font(.footnote).foregroundStyle(.secondary).wholeText() }
            OutdoorAttribution(text: list == .hikes ? Wanderland.attribution : ExploreText.attribution)
            PhotoCredits()
        }
        .padding(.vertical, 16)
        .plain()
    }

    @ViewBuilder private func row(_ r: ExploreRow) -> some View {
        let pick = gallery.pick(for: r, of: list)
        // (to choose an area for a ski day as many as possible are in sight)
        if let pick, query.isEmpty, list != .skiDay { picture(r, pick) } else { line(r, pick) }
    }

    /// A place with a photo of its own. Until that is loaded an example of what one does there, a town's card is plain.
    private func picture(_ r: ExploreRow, _ pick: ExplorePhotos.Pick) -> some View {
        Button { open(r) } label: {
            PhotoPoster(photo: pick.photo, next: pick.next, tone: pick.tone) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.title).font(.title3.bold()).lineLimit(3)
                    let about = [r.line, r.km.map(ExploreText.distance) ?? ""].filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !about.isEmpty { PartsText(NumberUnit.tied(about)).font(.subheadline).monospacedDigit() }
                    if pick.isExample { Text("Example photo").font(.caption) }
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(height: typeSize.isAccessibilitySize ? 300 : 200)
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .contentShape(.rect(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: [
            r.title,
            r.line,
            r.km.map(ExploreText.away) ?? "",
            pick.isExample ? String(localized: "The photo is an example.") : ""
        ].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityAction { open(r) }
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func line(_ r: ExploreRow, _ pick: ExplorePhotos.Pick?) -> some View {
        Button { open(r) } label: {
            let layout = typeSize
                .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) :
                AnyLayout(HStackLayout(spacing: 12))
            layout {
                if let pick, pick.isOfPlace,
                   !typeSize.isAccessibilitySize
                { PhotoPoster(photo: pick.photo) { EmptyView() }.frame(
                    width: 56,
                    height: 56
                ).clipShape(.rect(cornerRadius: 12, style: .continuous)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.title).foregroundStyle(.primary)
                    if !r.line
                        .isEmpty { PartsText(NumberUnit.tied(r.line)).font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let km = r.km {
                    Text(verbatim: ExploreText.distance(km)).font(.subheadline).foregroundStyle(.secondary)
                        .monospacedDigit().accessibilityLabel(Text(verbatim: ExploreText.away(km)))
                }
            }
            .padding(.vertical, 6)
            .frame(minHeight: 52)
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Palette.line)
    }

    private func open(_ r: ExploreRow) {
        switch list {
        case .ski: app.open(.outdoor(.area(.ski, r.id)))
        case .skiDay: app.open(.outdoor(.skiDay(r.id)))
        case .mtb: app.open(.outdoor(.area(.mtb, r.id)))
        case .hikes: app.open(.outdoor(.hike(r.id)))
        case .trips: if let t = r.place { app.open(.place(t.place)) }
        }
    }
}

/// Whose the photos are: a quiet line at the end of what shows them.
struct PhotoCredits: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.openSettings(at: .acknowledgement(Acknowledgement.photos)) } label: {
            Text("Photo credits").font(.caption2).underline().foregroundStyle(Color.secondary).frame(
                minWidth: 44,
                minHeight: 44,
                alignment: .leading
            ).contentShape(Rectangle())
        }
        .buttonStyle(.words)
    }
}

private extension View {
    /// Not a row: no line, no ground.
    func plain() -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

extension ExploreList {
    var title: LocalizedStringKey {
        switch self {
        case .ski: "Skiing"
        case .skiDay: "Ski day"
        case .mtb: "Mountain biking"
        case .hikes: "Hiking"
        case .trips: "Day trips"
        }
    }

    var prompt: LocalizedStringKey {
        switch self {
        case .ski, .skiDay: "Search ski areas"
        case .mtb: "Search bike areas"
        case .hikes: "Search hiking routes"
        case .trips: "Search places and towns"
        }
    }
}
