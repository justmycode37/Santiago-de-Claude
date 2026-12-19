import SwiftUI

/// What a place's card says (src/app/map-places.ts `openPlace`): tags such as Free, Eurokey or Wheelchair accessible,
/// and rows such as Address and Opening hours. Plain functions of the data, so they are tested.
nonisolated enum PlaceCard {
    /// Short facts about the place, in English (the strings of the string catalog).
    static func tags(_ x: MapPlaceDetails) -> [String] {
        var tags: [String] = []
        if x.f == "no" { tags.append("Free") }
        if x.f == "yes" { tags.append(x.pr.map { "Fee \($0)" } ?? "Fee") }
        if x.f == "mixed" { tags.append("Partly free") } // a free and a paying toilet, by cabin or by time of day
        // w: getting to the place, tw: the toilet itself. Station toilets only say the second.
        let wheelchair = ["yes": "Wheelchair accessible", "limited": "Partly wheelchair accessible", "no": "Not wheelchair accessible"]
        if let key = x.w ?? (x.tw != "yes" ? x.tw : nil), let text = wheelchair[key] { tags.append(text) }
        if x.tw == "yes" { tags.append("Wheelchair toilet") }
        if x.tw == "no", let w = x.w, w != "no" { tags.append("No wheelchair toilet") }
        if x.e != nil { tags.append("Eurokey") }
        if x.c != nil { tags.append("Baby changing") }
        let access = ["customers": "Customers only", "private": "Private", "permit": "Permit needed", "key": "Key needed",
                      "permissive": "Open to the public", "wheelchair": "Wheelchair users only", "unsure": "May be closed or locked"]
        if let k = x.k, let text = access[k] { tags.append(text) }
        return tags
    }

    /// The card's rows as (label, value); labels are keys of the string catalog.
    static func rows(_ x: MapPlaceDetails) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let a = x.a { rows.append(("Address", a)) }
        if let h = x.h { rows.append((h == "24/7" ? "Open" : "Opening hours", h == "24/7" ? "Day and night" : h)) }
        if let ft = x.ft ?? (x.f == "mixed" ? x.pr.map { "\($0) for some of the toilets" } : nil) { rows.append(("Fee", ft)) }
        if let l = x.l { rows.append(("Floor", l)) }
        if let d = x.d { rows.append(("About", d)) }
        if let o = x.o { rows.append(("Run by", o)) }
        if let p = x.p { rows.append(("Phone", p)) }
        if let u = x.u { rows.append(("Website", host(of: u))) }
        return rows
    }

    /// "https://www.example.ch/page" → "example.ch"
    static func host(of url: String) -> String {
        guard let host = URL(string: url)?.host else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The source line: "Source: OpenStreetMap".
    static func source(_ x: MapPlaceDetails?, sources: [String]) -> String? {
        let i = x?.s ?? 0
        return sources.indices.contains(i) ? sources[i] : nil
    }
}

extension MapPlace {
    /// The place as the app's shared place type, for `app.open(.place(…))`. The extra facts go in `info`: the keys of
    /// the engine's PoiInfo (`opening_hours`, `phone`, `website`) where they exist, and `address`, `tags` (one per
    /// line), `fee`, `floor`, `about`, `operator`, `source` besides.
    @MainActor func appPlace(sources: [String]) -> AppPlace {
        var info: [String: String] = [:]
        if let x = row.details {
            if let h = x.h { info["opening_hours"] = h }
            if let p = x.p { info["phone"] = p }
            if let u = x.u { info["website"] = u }
            if let a = x.a { info["address"] = a }
            if let l = x.l { info["floor"] = l }
            if let d = x.d { info["about"] = d }
            if let o = x.o { info["operator"] = o }
            if let ft = x.ft { info["fee"] = ft }
            let tags = PlaceCard.tags(x)
            if !tags.isEmpty { info["tags"] = tags.joined(separator: "\n") }
        }
        if let s = PlaceCard.source(row.details, sources: sources) { info["source"] = s }
        return AppPlace(id: "place:\(id)", name: title, subtitle: row.name == nil ? row.details?.a : category.label,
                        coordinate: coordinate, kind: .poi, symbol: PlaceGlyph.symbol(category.glyph),
                        category: category.label, info: info.isEmpty ? nil : info)
    }
}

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
            return (label, key == "website" ? PlaceCard.host(of: v) : v == "24/7" ? "Day and night" : v)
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
