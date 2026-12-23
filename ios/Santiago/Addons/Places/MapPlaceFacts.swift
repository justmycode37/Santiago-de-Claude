import SwiftUI

/// The card's extra facts for a place made by `MapPlace.appPlace`: tags, rows and the source. A place card (search's
/// `PlaceSheet`) can embed it; it draws nothing for places without these facts.
struct MapPlaceFacts: View {
    let place: AppPlace

    var body: some View {
        if let info = place.info, info["tags"] != nil || info["address"] != nil || info["source"] != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let tags = info["tags"] {
                    FlowTags(tags: tags.split(separator: "\n").map(String.init))
                }
                ForEach(rows(info), id: \.0) { label, value in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(LocalizedStringKey(label)).font(.caption).foregroundStyle(.secondary)
                        Text(value).font(.subheadline)
                    }
                }
                if let source = info["source"] {
                    Text("Source: \(source)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func rows(_ info: [String: String]) -> [(String, String)] {
        let pairs: [(String, String, String)] = [
            ("Address", "address", ""), ("Opening hours", "opening_hours", ""), ("Fee", "fee", ""), ("Floor", "floor", ""),
            ("About", "about", ""), ("Run by", "operator", ""), ("Phone", "phone", ""), ("Website", "website", ""),
        ]
        return pairs.compactMap { label, key, _ in
            guard let v = info[key] else { return nil }
            if key == "phone" { return ContactText.telURL(v) == nil ? nil : (label, ContactText.first(v)) }
            return (label, key == "website" ? PlaceCard.host(of: ContactText.first(v)) : v == "24/7" ? "Day and night" : v)
        }
    }
}

/// Small rounded tags that wrap onto several lines.
struct FlowTags: View {
    let tags: [String]
    @Environment(\.locale) private var locale

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                // (looked up in the string catalog in the app's language, shown as written: a tag such as "Fee …"
                // carries the data's own words, and as a LocalizedStringKey their Markdown would be drawn, links and all)
                Text(verbatim: String(localized: String.LocalizationValue(tag), bundle: AppLanguage.bundle(locale.language.languageCode?.identifier)))
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Palette.navy.opacity(0.14), in: Capsule())
                    .foregroundStyle(Palette.accentInk)
            }
        }
    }
}

/// Lays its children in rows, wrapping where a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for (i, size) in row.items {
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if rows[rows.count - 1].width + size.width > maxWidth, !rows[rows.count - 1].items.isEmpty { rows.append(Row()) }
            rows[rows.count - 1].items.append((i, size))
            rows[rows.count - 1].width += size.width + (rows[rows.count - 1].items.count > 1 ? spacing : 0)
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
