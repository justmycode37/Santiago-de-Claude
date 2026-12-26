import SwiftUI

/// What the empty search offers (`.results li.cats`): the departures of the nearest stop, "Restaurants", "Hotels", "Supermarkets" …; for
/// newcomers, town halls & migration offices and language courses come first (src/app/categories.ts).
struct CategoryChips: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons

    var body: some View {
        let groups = SearchCategories.forYou(newcomer: app.settings.settings.newcomer, events: addons.isEnabled(.events), hiking: search.offersHikes, skiing: search.openSkiDay != nil)
        if !groups.newcomer.isEmpty { section("New to Switzerland") { chips(groups.newcomer) } }
        section("Nearby") {
            Button { search.openNearestDepartures() } label: { IconChip(icon: .departures, title: Text("Departures")) }
            chips(groups.nearby)
        }
    }

    private func chips(_ all: [SearchCategory]) -> some View {
        ForEach(all) { c in Button { search.open(c) } label: { IconChip(icon: c.icon, title: Text(verbatim: SearchWords.string(c.label))) } }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder _ chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).type(12, 600, tracking: 0.24).textCase(.uppercase).foregroundStyle(Palette.barSecondary).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            WrapLayout(spacing: 8, lineSpacing: 8) { chips() }.buttonStyle(IconChipStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

/// A chip with a sign on its disc (`.cat-chip`).
struct IconChip: View {
    enum Look {
        case plain
        /// Something still to be set: an outline.
        case ghost
        /// On the home sheet: no ground, and the signs in the colour of the words.
        case home
    }
    let icon: SearchIcon
    let title: Text
    var look = Look.plain

    var body: some View {
        HStack(spacing: 8) {
            SearchIconView(icon: icon, size: 30, glyph: 16, line: 2.3, disc: look == .plain ? nil : look == .ghost ? (Palette.barSecondary, .white) : (Palette.pressed, Palette.barText))
            title.type(14, 600).foregroundStyle(look == .ghost ? Palette.barSecondary : Palette.barText).multilineTextAlignment(.leading)
        }
        .padding(.leading, look == .home ? 0 : 7)
        .padding(.trailing, look == .home ? 6 : 14)
        .padding(.vertical, look == .home ? 0 : 7)
        .frame(minHeight: 44)
        .background { if look == .plain { Capsule(style: .circular).fill(Palette.pressed) } else if look == .ghost { Capsule(style: .circular).strokeBorder(Palette.pressed, lineWidth: 1.5) } }
        .contentShape(Rectangle().inset(by: -4))
    }
}

/// Pressed it gives way a little.
struct IconChipStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.96 : 1) }
    }
}
