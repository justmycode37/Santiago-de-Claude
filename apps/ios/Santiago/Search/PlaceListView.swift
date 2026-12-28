import SwiftUI

/// A list of places with their pins on the map: a category's best ones in the part of the map in view, or the places a typed
/// search found. A row opens the place's card (apps/web/src/app/place-sheet.ts `renderList`).
struct PlaceListView: View {
    @Environment(SearchStore.self) private var search
    let list: PlaceList

    var body: some View {
        List {
            Group {
                if list.loading, list.places.isEmpty {
                    ForEach(0 ..< 5, id: \.self) { _ in ListedPlaceSkeleton().sheetRow() }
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
        .sheetList(hasHead: true)
        .animation(.smooth, value: list.places.map(\.id))
        .cardHead {
            VStack(spacing: 0) {
                SheetHeader(
                    Text(verbatim: SearchWords.string(list.title)),
                    subtitle: list.found.isEmpty ? nil : count,
                    onClose: search.closeList
                )
                if list.knowsHours || list.openNow { filters }
            }
        }
        .accessibilityAction(.escape) { search.closeList() }
        .task(id: list.loading) {
            guard !list.loading
            else { return AccessibilityNotification.Announcement(SearchWords.string(list.findingText)).post() }
            AccessibilityNotification
                .Announcement(list.places.isEmpty ? SearchWords.string(list.emptyText) : list.count).post()
        }
    }

    private var count: Text {
        (list.places.count == 1 ? Text("1 place") : Text("\(list.places.count) places")).monospacedDigit()
    }

    private var filters: some View {
        HStack(spacing: 8) {
            Button { Haptics.play(.select); search.showOpenOnly(!list.openNow) } label: { Label(
                "Open now",
                systemImage: list.openNow ? "checkmark" : "clock"
            ) }
            .buttonStyle(.chip(on: list.openNow))
            .accessibilityAddTraits(list.openNow ? .isSelected : [])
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

/// A place of the list: name, what and where it is, "Open · Closes 18:30", and its photo.
struct ListedPlaceRow: View {
    let place: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shared = place.appPlace
        Button { search.select(place) } label: {
            HStack(spacing: 14) {
                SearchIconView(icon: place.icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: place.title).font(.body.weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    if !about
                        .isEmpty
                    {
                        PartsText(about).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 6 : 1)
                    }
                    if let open = place.openText, !open.isEmpty { OpenText.text(
                        open,
                        isOpen: place.openNow,
                        stacked: typeSize.isAccessibilitySize
                    ).font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize, let url = place.photo.flatMap(URL.init(string:)) { PlaceThumbnail(
                    url: url,
                    isLogo: place.photoIsLogo,
                    size: 60
                ) }
            }
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.row)
        .accessibilityInputLabels([place.title])
        .accessibilityValue(search.role(of: shared).map { Text($0.word) } ?? Text(verbatim: ""))
        .accessibilityActions { PlaceActions(place: shared) }
        .contextMenu { PlaceActions(place: shared) }
        .modifier(PlaceSwipes(place: shared))
    }

    /// "Italian · 170 m · Bubenbergplatz 8, Bern"
    private var about: String {
        let kind = place.category.flatMap { $0.isEmpty ? nil : $0 } ?? place.subtitle.components(separatedBy: " · ")[0]
        return SearchWords.join(
            [SearchWords.line(kind), place.distance.map(Distance.shown) ?? "", place.address ?? ""]
                .filter { !$0.isEmpty },
            stacked: typeSize.isAccessibilitySize
        )
    }
}

/// A row while the places are looked for.
private struct ListedPlaceSkeleton: View {
    var body: some View {
        HStack(spacing: 12) {
            Circle().frame(width: 30, height: 30)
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
    private var isShown: Bool {
        search.list != nil && (search.areaOffered || isLoading) && app.mapPath.isEmpty && !app.searching && app
            .detent != .large
    }

    var body: some View {
        ZStack {
            if isShown {
                Button { search.searchArea() } label: {
                    HStack(spacing: 7) {
                        if isLoading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "magnifyingglass") }
                        Text(isLoading ? "Searching…" : "Search this area")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accentInk)
                    .frame(minHeight: 32)
                }
                .buttonStyle(.feltGlass)
                .buttonBorderShape(.capsule)
                .disabled(isLoading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: isShown)
    }
}
