import SwiftUI

/// A list of places with their pins on the map: a category's best ones in the part of the map in view, or the places a typed
/// search found. A row opens the place's card (src/app/place-sheet.ts `renderList`).
struct PlaceListView: View {
    @Environment(SearchStore.self) private var search
    let list: PlaceList

    var body: some View {
        List {
            Group {
                if list.loading, list.places.isEmpty {
                    ForEach(0..<5, id: \.self) { _ in ListedPlaceSkeleton().sheetRow() }
                } else if list.places.isEmpty {
                    empty.sheetRow(separator: .hidden)
                }
                ForEach(list.places) { r in
                    ListedPlaceRow(place: r).sheetRow()
                }
                if list.places.contains(where: \.fromOSM) { PlaceAttribution().sheetRow(separator: .hidden) }
            }
            .opacity(list.loading && !list.places.isEmpty ? 0.5 : 1)
        }
        .sheetList()
        .animation(.smooth, value: list.places.map(\.id))
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                SheetHeader(Text(verbatim: SearchWords.string(list.title)), subtitle: list.found.isEmpty ? nil : count, onClose: search.closeList)
                    .padding(.top, -14) // (it stands under the search field, not at the top of the sheet)
                if list.knowsHours || list.openNow { filters }
            }
        }
        .accessibilityAction(.escape) { search.closeList() }
        .task(id: list.loading) {
            guard !list.loading else { return AccessibilityNotification.Announcement(SearchWords.string(list.findingText)).post() }
            AccessibilityNotification.Announcement(list.places.isEmpty ? SearchWords.string(list.emptyText) : list.count).post()
        }
    }

    private var count: Text {
        (list.places.count == 1 ? Text("1 place") : Text("\(list.places.count) places")).monospacedDigit()
    }

    private var filters: some View {
        HStack(spacing: 8) {
            Button { search.showOpenOnly(!list.openNow) } label: { Label("Open now", systemImage: list.openNow ? "checkmark" : "clock") }
                .buttonStyle(.chip(on: list.openNow))
                .accessibilityAddTraits(list.openNow ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: list.openNow)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var empty: some View {
        let isOffline = !search.isOnline && list.message != nil
        SheetNote("\(list.emptyText)", symbol: isOffline ? "wifi.slash" : list.openNow ? "clock" : "mappin.slash") {
            if list.openNow, !list.found.isEmpty {
                Button("Show all places") { search.showOpenOnly(false) }.buttonStyle(.chip())
            } else if let c = list.category {
                Button("Try again") { search.load(c) }.buttonStyle(.chip())
            }
        }
    }
}

/// A place of the list: name, what it is, "Open · Closes 18:30 · 120 m", its address, and its photo.
struct ListedPlaceRow: View {
    let place: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shared = place.appPlace
        Button { search.select(place) } label: {
            HStack(spacing: 12) {
                SearchIconView(icon: place.icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: place.title).font(.body.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    if !kind.isEmpty { Text(verbatim: SearchWords.line(kind)).font(.subheadline).foregroundStyle(.secondary) }
                    if let line { line.font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 5 : 2) }
                    if let a = place.address, !a.isEmpty { Text(verbatim: a).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize, let url = place.photo.flatMap(URL.init(string:)) { PlaceThumbnail(url: url, isLogo: place.photoIsLogo, size: 60) }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 72)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.row)
        .accessibilityValue(search.role(of: shared).map { Text($0.word) } ?? Text(verbatim: ""))
        .accessibilityActions { PlaceActions(place: shared) }
        .contextMenu { PlaceActions(place: shared) }
        .modifier(PlaceSwipes(place: shared))
    }

    private var kind: String { place.category.flatMap { $0.isEmpty ? nil : $0 } ?? place.subtitle.components(separatedBy: " · ")[0] }

    private var line: Text? {
        var parts: [Text] = []
        if let open = place.openText, !open.isEmpty { parts.append(OpenText.text(open, isOpen: place.openNow)) }
        if let d = place.distance { parts.append(Text(verbatim: Distance.place(d))) }
        guard let first = parts.first else { return nil }
        return parts.dropFirst().reduce(first) { Text("\($0)\(Text(verbatim: " ·\u{A0}"))\($1)") }
    }
}

/// A row while the places are looked for.
private struct ListedPlaceSkeleton: View {
    var body: some View {
        HStack(spacing: 12) {
            Circle().frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 170, height: 13)
                Capsule().frame(width: 90, height: 11)
                Capsule().frame(width: 210, height: 11)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.fill.tertiary)
        .frame(minHeight: 80)
        .accessibilityHidden(true)
    }
}

/// "Search this area" on glass over the map, once the map was moved by hand while a list is on show.
struct SearchAreaButton: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    private var isLoading: Bool { search.list?.loading == true && !(search.list?.places.isEmpty ?? true) }
    private var isShown: Bool { search.list != nil && (search.areaOffered || isLoading) && app.path.isEmpty && !app.searching && app.detent != .large }

    var body: some View {
        ZStack {
            if isShown {
                Button { search.searchArea() } label: {
                    HStack(spacing: 7) {
                        if isLoading { ProgressView().controlSize(.small) } else { Image(systemName: "magnifyingglass") }
                        Text(isLoading ? "Searching…" : "Search this area")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accentInk)
                    .frame(minHeight: 32)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(isLoading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: isShown)
    }
}
