import SwiftUI

/// What the empty search offers: the departures of the nearest stop, "Restaurants", "Hotels", "Supermarkets" …; for newcomers, town
/// halls & migration offices and language courses come first (src/app/categories.ts).
struct CategoryChips: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Chip: Identifiable {
        var id: String
        var title: String
        var icon: SearchIcon
        var action: () -> Void
    }

    var body: some View {
        let groups = SearchCategories.forYou(newcomer: app.settings.settings.newcomer, events: addons.isEnabled(.events), hiking: search.offersHikes)
        let departures = Chip(id: "departures", title: String(localized: "Departures"), icon: SearchIcon(symbol: "clock")) {
            search.openNearestDepartures()
        }
        VStack(alignment: .leading, spacing: 0) {
            if !groups.newcomer.isEmpty { section("New to Switzerland", groups.newcomer.map(chip)) }
            section("Nearby", [departures] + groups.nearby.map(chip))
        }
    }

    private func chip(_ c: SearchCategory) -> Chip { Chip(id: c.id, title: SearchWords.string(c.label), icon: c.icon) { search.open(c) } }

    private func section(_ title: LocalizedStringKey, _ chips: [Chip]) -> some View {
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        return VStack(alignment: .leading, spacing: 6) {
            SheetHeading(title)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: chips.count, by: columns)), id: \.self) { i in
                    GridRow {
                        button(chips[i])
                        if columns == 2 { if i + 1 < chips.count { button(chips[i + 1]) } else { Color.clear.frame(height: 1) } }
                    }
                }
            }
        }
    }

    private func button(_ c: Chip) -> some View {
        Button(action: c.action) {
            HStack(spacing: 10) {
                SearchIconView(icon: c.icon, size: 30)
                Text(verbatim: c.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(.leading, 9).padding(.trailing, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressFade())
    }
}
