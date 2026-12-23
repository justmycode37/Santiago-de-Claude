import Foundation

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
        if let p = x.p, ContactText.telURL(p) != nil { rows.append(("Phone", ContactText.first(p))) }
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
