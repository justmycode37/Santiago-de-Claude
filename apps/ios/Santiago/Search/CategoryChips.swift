import SwiftUI

/// What the empty search offers: the departures of the nearest stop, "Restaurants", "Hotels", "Supermarkets" …; for newcomers, town
/// halls & migration offices and language courses come first (apps/web/src/app/categories.ts). As many beside each other as there is room for.
struct CategoryChips: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons

    private struct Chip: Identifiable {
        var id: String
        var title: String
        var icon: SearchIcon
        var action: () -> Void
    }

    var body: some View {
        let groups = SearchCategories.forYou(
            newcomer: app.settings.settings.newcomer,
            events: addons.isEnabled(.events),
            hiking: search.offersHikes,
            skiing: search.offersSkiDay
        )
        let departures = Chip(
            id: "departures",
            title: String(localized: "Departures"),
            icon: SearchIcon(symbol: "clock")
        ) {
            search.openNearestDepartures()
        }
        VStack(alignment: .leading, spacing: 0) {
            if !groups.newcomer.isEmpty { section("New to Switzerland", groups.newcomer.map(chip)) }
            section("Nearby", [departures] + groups.nearby.map(chip))
        }
    }

    private func chip(_ c: SearchCategory)
        -> Chip
    {
        Chip(id: c.id, title: SearchWords.string(c.label), icon: c.icon) { search.open(c) }
    }

    private func section(_ title: LocalizedStringKey, _ chips: [Chip]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LargeHeading(title)
            FlowRows(spacing: 8) {
                ForEach(chips) { c in
                    Button(action: c.action) { DiscChipLabel(symbol: c.icon.symbol, title: Text(verbatim: c.title)) }
                        .buttonStyle(PressFade())
                }
            }
        }
    }
}

/// A chip with its symbol on a small light disc, as the web's.
struct DiscChipLabel: View {
    let symbol: String
    let title: Text
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        let d = SearchIconView.width(32, scale)
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: d * 0.47)).frame(width: d, height: d).background(
                Palette.sheet,
                in: Circle()
            ).accessibilityHidden(true)
            title.font(.body.weight(.medium)).multilineTextAlignment(.leading)
        }
        .foregroundStyle(.primary)
        .padding(.leading, 6)
        .padding(.trailing, 16)
        .padding(.vertical, 6)
        .background(Palette.quiet, in: Capsule())
        .contentShape(Capsule())
    }
}

/// Views one after the other, on as many lines as they need.
struct FlowRows: Layout {
    var spacing = 8.0

    private func places(_ width: CGFloat, _ all: Subviews) -> (at: [CGRect], size: CGSize) {
        var out: [CGRect] = [], x = 0.0, y = 0.0, line = 0.0, widest = 0.0
        for v in all {
            let ideal = v.sizeThatFits(.unspecified), s = ideal.width > width ? v.sizeThatFits(.init(
                width: width,
                height: nil
            )) : ideal
            if x > 0, x + s.width > width { (x, y, line) = (0, y + line + spacing, 0) }
            out.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            (x, line) = (x + s.width + spacing, max(line, s.height))
            widest = max(widest, x - spacing)
        }
        return (out, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        places(
            proposal.width ?? .infinity,
            subviews
        ).size
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, r) in zip(subviews, places(b.width, subviews).at) { v.place(
            at: CGPoint(x: b.minX + r.minX, y: b.minY + r.minY),
            proposal: .init(r.size)
        ) }
    }
}
