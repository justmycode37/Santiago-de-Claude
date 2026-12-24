import SwiftUI

/// A list of places with their pins on the map (`renderList` in src/app/place-sheet.ts): a category's best ones in the part of the map in
/// view, or the places a typed search found. A row opens the place's card.
struct PlaceListView: View {
    @Environment(SearchStore.self) private var search
    let list: PlaceList

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if list.places.isEmpty {
                    Text(verbatim: SearchWords.string(list.loading ? list.findingText : list.emptyText)).type(14, line: 19).foregroundStyle(Palette.ink3)
                        .padding(.horizontal, 16).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(list.places) { r in
                    ListedPlaceRow(place: r).overlay(alignment: .top) { if r.id != list.places.first?.id { Palette.line.frame(height: 1) } }
                }
                .opacity(list.loading ? 0.5 : 1)
                if !list.loading { choices }
                if !list.loading || !list.places.isEmpty {
                    PlaceAttribution().foregroundStyle(Palette.ink3).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 18)
                }
            }
        }
        .scrollIndicators(.hidden)
        .sheetHead { SheetHeader(Text(verbatim: SearchWords.string(list.title)), subtitle: list.loading && list.places.isEmpty ? nil : Text(verbatim: list.count), onClose: search.closeList) }
        .accessibilityAction(.escape) { search.closeList() }
        .task(id: list.loading) {
            guard !list.loading else { return AccessibilityNotification.Announcement(SearchWords.string(list.findingText)).post() }
            AccessibilityNotification.Announcement(list.places.isEmpty ? SearchWords.string(list.emptyText) : list.count).post()
        }
    }

    /// What else there is to do with it, at its end.
    @ViewBuilder private var choices: some View {
        let offersAgain = list.found.isEmpty && list.category != nil
        if list.knowsHours || list.openNow || offersAgain {
            HStack(spacing: 8) {
                if offersAgain, let c = list.category { Button("Try again") { search.load(c) }.buttonStyle(.chip()) }
                else {
                    Button("Open now") { search.showOpenOnly(!list.openNow) }.buttonStyle(.chip(on: list.openNow)).accessibilityAddTraits(list.openNow ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .overlay(alignment: .top) { if !list.places.isEmpty { Palette.line.frame(height: 1) } }
        }
    }
}

/// A place of the list (`.ps-row`): its name, what it is, "Open · Closes 18:30 · 170 m · Bubenbergplatz 8", and its photo or its sign.
struct ListedPlaceRow: View {
    let place: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shared = place.appPlace, isLarge = typeSize.isAccessibilitySize
        Button { search.select(place) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: place.title).type(16, 700, line: 21).foregroundStyle(Palette.ink).lineLimit(isLarge ? 4 : 1)
                    Group {
                        Text(verbatim: SearchWords.line(kind))
                        if let about { about }
                    }
                    .type(13.5, line: 18)
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(isLarge ? 6 : 1)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !isLarge {
                    if let url = place.photo.flatMap(URL.init(string:)) { PlaceThumbnail(url: url, isLogo: place.photoIsLogo, size: 76, corner: 12, margin: 8) { sign } } else { sign }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.row(bleed: 0, pressed: Palette.tonal))
        .accessibilityInputLabels([place.title])
        .accessibilityValue(search.role(of: shared).map { Text($0.word) } ?? Text(verbatim: ""))
        .accessibilityActions { PlaceActions(place: shared) }
        .contextMenu { PlaceActions(place: shared) }
    }

    private var sign: some View { SearchIconView(icon: place.icon, size: 44, glyph: 22).frame(width: 76, height: 76) }

    /// "Italian"
    private var kind: String { place.category.flatMap { $0.isEmpty ? nil : $0 } ?? place.subtitle.components(separatedBy: " · ")[0] }

    /// "Open · Closes 18:30 · 170 m · Bubenbergplatz 8, Bern"
    private var about: Text? {
        let isLarge = typeSize.isAccessibilitySize, rest = [place.distance.map(Distance.shown) ?? "", place.address ?? ""].filter { !$0.isEmpty }
        guard let open = place.openText, !open.isEmpty else { return rest.isEmpty ? nil : Text(verbatim: SearchWords.join(rest, stacked: isLarge)) }
        return Text("\(OpenText.text(open, isOpen: place.openNow, stacked: isLarge))\(Text(verbatim: rest.isEmpty ? "" : SearchWords.join([""] + rest, stacked: isLarge)))")
    }
}

/// "Search this area" over the map (`.float-chip`), once the map was moved by hand while a list is on show.
struct SearchAreaButton: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    private var isLoading: Bool { search.list?.loading == true && !(search.list?.places.isEmpty ?? true) }
    private var isShown: Bool { search.list != nil && (search.areaOffered || isLoading) && app.inSheet == nil && !app.searching && app.detent != .full }

    var body: some View {
        ZStack {
            if isShown {
                Button { search.searchArea() } label: {
                    Text(isLoading ? "Searching…" : "Search this area")
                }
                .buttonStyle(.floatChip)
                .disabled(isLoading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: isShown)
    }
}
