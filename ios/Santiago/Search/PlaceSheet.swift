import SwiftUI

/// A place's card in the sheet, as Google Maps shows one: photo, name, kind, open now and the week's hours, address,
/// phone, website, and the ways on: Directions (to here), Start from here, Save / Set as Home or Work, and for a stop,
/// its Departures (src/app/place-sheet.ts).
struct PlaceSheet: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var details: PlaceDetails

    init(place: AppPlace) {
        self.place = place
        _details = State(initialValue: PlaceDetails.from(info: place.info ?? [:]))
    }

    /// The place as it is now: a dropped pin gets the name of what stands there.
    private var current: AppPlace { search.latest(place) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                photo
                header
                actions
                info
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.path.removeAll { $0 == .place(place) || $0 == .place(current) } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Close")
            }
        }
        .onAppear { search.cardOpened(SearchResult(place: current)) }
        .onDisappear { search.cardClosed(id: place.id) }
        .task(id: place.id) { await search.showDetails(of: place) { details = $0 } }
    }

    // MARK: Parts

    @ViewBuilder private var photo: some View {
        if let s = details.photo, let url = URL(string: s) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: details.photoIsLogo ? .fit : .fill).padding(details.photoIsLogo ? 24 : 0)
                case .failure:
                    Color.clear
                default:
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: details.photoIsLogo ? 110 : 180)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SearchIconView(icon: current.searchIcon, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(current.name).font(.title2.weight(.bold))
                if let kind = kindLine { Text(kind).font(.subheadline).foregroundStyle(.secondary) }
                if let open = details.open {
                    Text(open.text).font(.subheadline.weight(.semibold)).foregroundStyle(open.open.map { $0 ? AnyShapeStyle(Palette.accentInk) : AnyShapeStyle(Palette.alert) } ?? AnyShapeStyle(.secondary))
                }
            }
        }
    }

    /// "Restaurant, Italian", "Train, Bus", "3011 Bern": what it is.
    private var kindLine: String? {
        let c = current.category.flatMap { $0.isEmpty ? nil : $0 } ?? (details.category.isEmpty ? nil : details.category)
        let line = c ?? current.subtitle.map { SearchStoreText.stable($0) }
        return line.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var actions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { directions() } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                    .buttonStyle(.borderedProminent)
                Button { startHere() } label: { Label("Start from here", systemImage: "location.fill") }
                    .buttonStyle(.bordered)
                if current.kind == .stop {
                    Button { app.open(.departures(current)) } label: { Label("Departures", systemImage: "clock.fill") }
                        .buttonStyle(.bordered)
                    StationPlaceButton(stationID: current.kanteID ?? current.id, name: current.name, platform: current.info?["platform"] ?? "",
                                       coordinate: current.coordinate, style: .bordered)
                }
                saveMenu
            }
            .tint(Palette.accent)
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private var saveMenu: some View {
        let role = search.role(of: current)
        Menu {
            if role == nil {
                Button("Save place", systemImage: "star") { search.toggleStar(current) }
            } else if role == .fav {
                Button("Remove from saved", systemImage: "star.slash", role: .destructive) { search.toggleStar(current) }
            } else if let s = current.historyPlace.flatMap({ search.saved.find($0) }) {
                Button("Remove \(s.role.name)", systemImage: "trash", role: .destructive) { search.saved.remove(s.id) }
            }
            if role != .home { Button("Set as Home", systemImage: "house.fill") { search.setRole(.home, current) } }
            if role != .work { Button("Set as Work", systemImage: "briefcase.fill") { search.setRole(.work, current) } }
        } label: {
            switch role {
            case .home: Label("Home", systemImage: "house.fill")
            case .work: Label("Work", systemImage: "briefcase.fill")
            case .fav: Label("Saved", systemImage: "star.fill")
            case nil: Label("Save", systemImage: "star")
            }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder private var info: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let address = addressLine { infoRow("mappin.and.ellipse", address) }
            if !details.summary.isEmpty { infoRow("fork.knife", details.summary) }
            if !details.phone.isEmpty {
                infoRow("phone.fill", details.phone, link: URL(string: "tel:" + details.phone.filter { $0.isNumber || $0 == "+" }))
            }
            if !details.website.isEmpty {
                infoRow("globe", details.website.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""),
                        link: URL(string: details.website))
            }
            if !details.wheelchair.isEmpty { infoRow("figure.roll", details.wheelchair) }
            if !details.weekLines.isEmpty {
                DisclosureGroup {
                    let today = OpeningHours.todayLine(details.weekLines)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(details.weekLines.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.subheadline).fontWeight(i == today ? .bold : .regular).foregroundStyle(i == today ? Color.primary : Color.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                } label: {
                    Label("Opening hours", systemImage: "clock").foregroundStyle(.primary)
                }
                .padding(.vertical, 10)
            } else if !details.hoursText.isEmpty {
                infoRow("clock", details.hoursText)
            }
            if current.info?[PlaceInfo.osmID] != nil {
                Text("Details © OpenStreetMap contributors").font(.caption2).foregroundStyle(.tertiary).padding(.top, 10)
            }
        }
    }

    private var addressLine: String? {
        if let a = current.info?[PlaceInfo.address], !a.isEmpty { return a }
        if !details.address.isEmpty { return details.address }
        if current.kind == .address || current.kind == .pin { return current.subtitle.flatMap { $0.isEmpty ? nil : $0 } }
        return nil
    }

    private func infoRow(_ symbol: String, _ text: String, link: URL? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(Palette.accentInk)
            if let link { Link(text, destination: link).foregroundStyle(Palette.accentInk) } else { Text(text) }
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: Actions

    private func directions() {
        if let hp = current.historyPlace, current.kind != .pin { search.history.record(place: hp) }
        search.plan(to: current)
    }

    private func startHere() {
        app.from = current
        if app.to != nil {
            if app.path.last != .journeys { app.open(.journeys) }
        } else {
            app.popToRoot()
            search.flash("Your trip starts at \(current.name). Where to?")
        }
    }
}

/// Text helpers for the card.
enum SearchStoreText {
    /// A grey line without distance, rating and "Open"/"Closed" (what stays true of a place).
    static func stable(_ s: String) -> String { HistoryRules.stableSubtitle(s) }
}
