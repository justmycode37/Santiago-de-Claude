import Foundation

/// What a place's card says (apps/web/src/app/map-places.ts `openPlace`): short facts such as Free, Eurokey or Wheelchair accessible, and what
/// has a row. Search/PlaceSheet.swift shows them. Plain functions of the data, so they are tested.
nonisolated enum PlaceCard {
    /// Short facts about the place, in English (the strings of the string catalog).
    static func tags(_ x: MapPlaceDetails) -> [String] {
        var tags: [String] = []
        if x.f == "no" { tags.append("Free") }
        if x.f == "yes", !(ownWords(x).map(namesAPrice) ?? false) { tags.append(x.pr.map { "Fee \($0)" } ?? "Fee") }
        if x.f == "mixed" { tags.append("Partly free") } // a free and a paying toilet, by cabin or by time of day
        // w: getting to the place, tw: the toilet itself. Station toilets only say the second.
        let wheelchair = [
            "yes": "Wheelchair accessible",
            "limited": "Partly wheelchair accessible",
            "no": "Not wheelchair accessible"
        ]
        if let key = x.w ?? (x.tw != "yes" ? x.tw : nil), let text = wheelchair[key] { tags.append(text) }
        if x.tw == "yes" { tags.append("Wheelchair toilet") }
        if x.tw == "no", let w = x.w, w != "no" { tags.append("No wheelchair toilet") }
        if x.e != nil { tags.append("Eurokey") }
        if x.c != nil { tags.append("Baby changing") }
        let access = [
            "customers": "Customers only",
            "private": "Private",
            "permit": "Permit needed",
            "key": "Key needed",
            "permissive": "Open to the public",
            "wheelchair": "Wheelchair users only",
            "unsure": "May be closed or locked"
        ]
        if let k = x.k, let text = access[k] { tags.append(text) }
        return tags
    }

    /// What the fee is for, or where only some of it costs, how much. The card names a price once: at the top (`tags`), or here in the
    /// words of who runs the place, when these say more than the price at the top or another one.
    static func fee(_ x: MapPlaceDetails) -> String? {
        ownWords(x) ??
            (x.f == "mixed" && x.ft == nil ? x.pr.map { String(localized: "\($0) for some of the toilets") } : nil)
    }

    /// The words of the city or the railway about the fee, from which the price was read (tools/build-toilets.mts); nil where they say
    /// no more than the short facts do: "Gebühr Fr. 1.-- oder Eurokey" beside "Fee CHF 1.00" and "Eurokey".
    private static func ownWords(_ x: MapPlaceDetails) -> String? {
        guard let words = x.ft, x.f == "yes", let price = x.pr, price.hasPrefix("CHF "),
              let amount = Double(price.dropFirst(4)) else { return x.ft }
        let amounts = words.matches(of: #/\d+(?:[.,]\d+)?/#).map { Double($0.output.replacing(",", with: ".")) }
        guard amounts == [amount] else { return words }
        let rest = Set(words.lowercased().split { !$0.isLetter }.map(String.init))
        let known = ["gebühr", "fr", "sfr", "chf", "franken", "oder"] + (x.e != nil ? [
            "mit",
            "eurokey",
            "gratis",
            "kostenlos"
        ] : [])
        return rest.isSubset(of: known) ? nil : words
    }

    private static func namesAPrice(_ words: String) -> Bool {
        words.firstMatch(of: #/(?:CHF|Fr\.?)\s*\d|\d\s*(?:CHF|Fr\.|Franken|Euro\b|\.[-–])/#.ignoresCase()) != nil
    }

    /// The source line: "Source: OpenStreetMap".
    static func source(_ x: MapPlaceDetails?, sources: [String]) -> String? {
        let i = x?.s ?? 0
        return sources.indices.contains(i) ? sources[i] : nil
    }
}

extension MapPlace {
    /// The place as the app's shared place type, for `app.open(.place(…))`. What is known of it goes in `info`, under the keys the place
    /// card reads (`PlaceInfo`).
    @MainActor func appPlace(sources: [String]) -> AppPlace {
        var info: [String: String] = [:]
        if let x = row.details {
            info[PlaceInfo.openingHours] = x.h
            info[PlaceInfo.phone] = x.p
            info[PlaceInfo.website] = x.u
            info[PlaceInfo.address] = x.a
            info[PlaceInfo.floor] = x.l
            info[PlaceInfo.about] = x.d
            info[PlaceInfo.runBy] = x.o
            info[PlaceInfo.fee] = PlaceCard.fee(x)
            let tags = PlaceCard.tags(x)
            if !tags.isEmpty { info[PlaceInfo.facts] = tags.joined(separator: "\n") }
        }
        if let s = PlaceCard.source(row.details, sources: sources) { info[PlaceInfo.source] = s }
        return AppPlace(
            id: "place:\(id)",
            name: title,
            ownName: ownName,
            subtitle: row.name == nil ? row.details?.a : category.label,
            coordinate: coordinate,
            kind: .poi,
            symbol: PlaceGlyph.symbol(category.glyph),
            category: category.label,
            info: info.isEmpty ? nil : info
        )
    }
}
