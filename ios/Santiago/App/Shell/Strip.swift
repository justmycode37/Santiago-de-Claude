import SwiftUI

/// The strip over the tabs, the same view on every page: "Where to?", and under way the trip. When the search is open it is its field: it
/// moves up with the keyboard, and the results are over it.
struct Strip: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        ZStack {
            if !app.searching, case .trip(let trip) = tracking.strip { TripStrip(trip: trip).transition(.opacity) } else { SearchStrip().transition(.opacity) }
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .glassEffect(.regular.tint(Palette.sheet.opacity(Self.ground)).interactive(), in: .rect(cornerRadius: 27)) // (its words stay readable over a badge)
    }

    /// How much of the page's colour is in its glass.
    #if DEBUG
    private static let ground = UserDefaults.standard.object(forKey: "santiago.strip-ground") == nil ? 0.4 : UserDefaults.standard.double(forKey: "santiago.strip-ground")
    #else
    private static let ground = 0.4
    #endif
}

/// "Where to?" with Santiago's pin, and the turn arrow, which opens the trip with both ends. Open, a field to type in.
private struct SearchStrip: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @FocusState private var isTyping: Bool

    var body: some View {
        HStack(spacing: 12) {
            if search.isSubmitting {
                ProgressView().controlSize(.small).frame(width: 20).accessibilityLabel("Searching…")
            } else {
                SantiagoPin().frame(width: 18, height: 24)
            }
            if app.searching { field } else {
                Button { app.searching = true } label: {
                    Text("Where to?").font(.title3.weight(.medium)).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the search")
            }
            if !search.query.isEmpty {
                end("xmark.circle.fill", "Clear the destination") { search.setQuery("") }.foregroundStyle(.secondary)
            } else if search.assigning == nil {
                end("arrow.turn.up.right", "Choose where the trip starts") {
                    app.searching = false
                    app.open(.journeys)
                }
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onChange(of: app.searching) { _, on in isTyping = on }
    }

    private var field: some View {
        TextField(text: Binding(get: { search.query }, set: { search.setQuery($0) }), prompt: Text(search.assigning?.searchPrompt ?? "Stop, place or address")) { EmptyView() }
        // (said here: the field does not pass its label on)
        .accessibilityLabel(search.assigning.map { Text($0.searchPrompt) } ?? Text("Destination: search places, food, shops and addresses"))
        .font(.title3)
        .tint(Palette.accent)
        .focused($isTyping)
        .submitLabel(.search)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { search.submitTyped() }
        .frame(minHeight: 54)
        .onAppear { isTyping = true }
    }

    private func end(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The trip under way: its line, what comes next, and a grey line. A tap opens the guide on the map.
private struct TripStrip: View {
    let trip: StripContent.Trip
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.showGuide(trip.id) } label: {
            HStack(spacing: 12) {
                if let line = trip.line { LineBadge(line, icon: true) } else { Image(systemName: trip.symbol).font(.title3).frame(width: 30) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: trip.title).font(.body.weight(.semibold)).foregroundStyle(trip.isAlert ? Palette.alert : .primary)
                    if !trip.detail.isEmpty { Text(verbatim: trip.detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up").font(.body.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.leading, 14)
            .padding(.trailing, 18)
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the guide")
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// What lies over the page while the search is open: its rows, over the field at the foot.
struct SearchPageView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        SearchContent()
            .safeAreaBar(edge: .top, spacing: 0) {
                HStack {
                    Text(search.assigning?.setTitle ?? "Where to?").font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    RoundGlassButton("xmark", label: "Close the search", action: search.leaveSearch)
                }
                .padding(.leading, 20)
                .padding(.trailing, ShellSize.side)
                .padding(.top, 6)
                .padding(.bottom, 8)
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            }
            .safeAreaPadding(.bottom, app.stripHeight + 16)
            .background(Palette.sheet.ignoresSafeArea())
            .accessibilityAction(.escape, search.leaveSearch)
    }
}
