import SwiftUI

/// What the empty search offers: "Restaurants", "Hotels", "Supermarkets" …; for newcomers, town halls & migration
/// offices and language courses come first (src/app/categories.ts).
struct CategoryChips: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons

    var body: some View {
        let groups = SearchCategories.forYou(newcomer: app.settings.settings.newcomer, events: addons.isEnabled(.events))
        VStack(alignment: .leading, spacing: 0) {
            if !groups.newcomer.isEmpty { section("New to Switzerland", groups.newcomer) }
            section("Nearby", groups.nearby)
        }
    }

    private func section(_ title: LocalizedStringKey, _ categories: [SearchCategory]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SheetHeading(title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(categories) { c in
                    Button { search.open(c) } label: {
                        HStack(spacing: 8) {
                            SearchIconView(icon: c.icon, size: 28)
                            Text(c.label).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 6).padding(.trailing, 10).padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
