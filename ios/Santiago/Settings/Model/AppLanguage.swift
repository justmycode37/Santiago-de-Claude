import Foundation
import Synchronization

/// The languages the app can be shown in (src/translate.ts): English, German, French and Italian are the app's own, from
/// the string catalog; the other 245 are Google Translate's, and `Settings.language` keeps its code of one.
nonisolated struct AppLanguage: Hashable, Identifiable, Sendable {
    /// Google Translate's code.
    let code: String
    /// The language's name in English.
    let englishName: String

    var id: String { code }

    /// The code as the system writes it ("iw" is "he").
    var tag: String { Self.tags[code] ?? code }
    /// The language alone, for its names. Dates and numbers are written with `formats`.
    var locale: Locale { Locale(identifier: tag) }
    /// The language with the traveller's own region and habits: 24 hours or AM and PM, the week's first day, the order of a date.
    func formats(like device: Locale = .current) -> Locale {
        var c = Locale.Components(identifier: tag)
        // (as the language's region, which also orders a date: "6 December"; Portuguese of Portugal keeps its own)
        if c.languageComponents.region == nil { c.languageComponents.region = device.region } else { c.region = device.region }
        c.hourCycle = device.hourCycle
        c.firstDayOfWeek = device.firstDayOfWeek
        c.calendar = device.calendar.identifier
        c.measurementSystem = device.measurementSystem
        return Locale(components: c)
    }
    /// Its words are in the app itself, so nothing is asked of Google.
    var isOwn: Bool { code == "en" || code == "de" || code == "fr" || code == "it" }
    var isRightToLeft: Bool { Self.rightToLeft.contains(code) }

    static let english = AppLanguage(code: "en", englishName: "English")
    static let german = AppLanguage(code: "de", englishName: "German")
    static let french = AppLanguage(code: "fr", englishName: "French")
    static let italian = AppLanguage(code: "it", englishName: "Italian")

    /// The language a saved code or a language tag of the device stands for ("de-CH", "he", "zh-Hant-HK"); nil for one there is none for.
    static func of(_ tag: String?) -> AppLanguage? {
        guard let tag, !tag.isEmpty else { return nil }
        if !PerfFlags.useOld {
            switch tag {
            case "en": return .english
            case "de": return .german
            case "fr": return .french
            case "it": return .italian
            default:
                // Fast path for device tags like "de-CH", "en_GB", "fr-CH", "it-IT" without touching the 249-language table.
                if let sep = tag.firstIndex(where: { $0 == "-" || $0 == "_" }), tag.distance(from: tag.startIndex, to: sep) == 2 {
                    let prefix = tag[..<sep]
                    let rest = tag[tag.index(after: sep)...]
                    if prefix.caseInsensitiveCompare("en") == .orderedSame { return .english }
                    if prefix.caseInsensitiveCompare("de") == .orderedSame { return .german }
                    if prefix.caseInsensitiveCompare("it") == .orderedSame { return .italian }
                    if prefix.caseInsensitiveCompare("fr") == .orderedSame && rest.caseInsensitiveCompare("CA") != .orderedSame { return .french }
                }
            }
        }
        if let exact = byCode[tag] { return exact }
        let lower = tag.lowercased(), base = lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lower
        if base == "zh" { return byCode[["hant", "-tw", "-hk", "-mo"].contains(where: lower.contains) ? "zh-TW" : "zh-CN"] }
        return byCode[aliases[base] ?? base]
    }

    /// The language the app is in: the chosen one; without a choice the first of the device's that is the app's own, else
    /// English (Google is asked only for a language that was chosen).
    static func effective(_ chosen: String?, device: [String]) -> AppLanguage {
        of(chosen) ?? device.lazy.compactMap(of).first(where: \.isOwn) ?? .english
    }

    /// The top of the list: English, the device's languages, the one in use and the app's own.
    static func suggested(current: AppLanguage, device: [String]) -> [AppLanguage] {
        var seen = Set<String>()
        return ([.english] + device.compactMap(of) + [current, .german, .french, .italian]).filter { seen.insert($0.code).inserted }
    }

    // MARK: Names

    /// The language's name in another: "Hebräisch" for Hebrew in German; its English name where the system knows none.
    func name(in other: AppLanguage) -> String {
        if other.code == "en" { return englishName }
        if !PerfFlags.useOld, let cached = Self.catalog(in: other).names[code] { return cached }
        return systemName(in: other) ?? englishName
    }

    /// Its own name for itself: "Français"; nil where the system knows none.
    var ownName: String? {
        if code == "en" { return "English" }
        if !PerfFlags.useOld { return Self.ownNames[code] ?? nil }
        return systemName(in: self)
    }

    private func systemName(in other: AppLanguage) -> String? {
        guard Self.known.contains(other.locale.language.languageCode?.identifier ?? ""),
              let name = other.locale.localizedString(forIdentifier: tag), !name.isEmpty, name != tag else { return nil }
        return name.prefix(1).uppercased(with: other.locale) + name.dropFirst()
    }

    private static let known = Set(Locale.availableIdentifiers.map { String($0.prefix(while: { $0 != "_" && $0 != "-" })) })

    private static let ownNames: [String: String?] = Dictionary(uniqueKeysWithValues: all.map { lang in
        (lang.code, lang.code == "en" ? "English" : lang.systemName(in: lang))
    })

    private struct Catalog: Sendable {
        var sorted: [AppLanguage]
        var names: [String: String]
        var searchKeys: [String: String]
    }
    private static let catalogCache = Mutex<[String: Catalog]>([:])

    private static func catalog(in current: AppLanguage) -> Catalog {
        if let hit = catalogCache.withLock({ $0[current.code] }) { return hit }
        let loc = current.locale
        let hasKnown = known.contains(loc.language.languageCode?.identifier ?? "")
        var names: [String: String] = [:]
        names.reserveCapacity(all.count)
        var pairs: [(AppLanguage, String)] = []
        pairs.reserveCapacity(all.count)
        var keys: [String: String] = [:]
        keys.reserveCapacity(all.count)
        for lang in all {
            let localized: String
            if current.code == "en" {
                localized = lang.englishName
            } else if hasKnown, let n = loc.localizedString(forIdentifier: lang.tag), !n.isEmpty, n != lang.tag {
                localized = n.prefix(1).uppercased(with: loc) + n.dropFirst()
            } else {
                localized = lang.englishName
            }
            names[lang.code] = localized
            pairs.append((lang, localized))
            let own = (ownNames[lang.code] ?? nil) ?? ""
            keys[lang.code] = fold("\(lang.code) \(lang.englishName) \(localized) \(own)")
        }
        pairs.sort { $0.1.compare($1.1, locale: loc) == .orderedAscending }
        let built = Catalog(sorted: pairs.map(\.0), names: names, searchKeys: keys)
        catalogCache.withLock { cache in
            if cache.count > 8 { cache.removeAll() }
            cache[current.code] = built
        }
        return built
    }

    /// A search is found in the code, the English name, the name shown and the language's own, without accents or capitals.
    func matches(_ query: String, in current: AppLanguage) -> Bool {
        let q = Self.fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return true }
        if !PerfFlags.useOld, let key = Self.catalog(in: current).searchKeys[code] {
            return key.contains(q)
        }
        return Self.fold([code, englishName, name(in: current), ownName ?? ""].joined(separator: " ")).contains(q)
    }

    static func fold(_ s: String) -> String {
        if !PerfFlags.useOld, s.utf8.allSatisfy({ $0 < 0x80 }) {
            return s.lowercased()
        }
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    /// Every language, by its name in `current`.
    static func all(in current: AppLanguage) -> [AppLanguage] {
        if !PerfFlags.useOld { return catalog(in: current).sorted }
        return all.map { ($0, $0.name(in: current)) }.sorted { $0.1.compare($1.1, locale: current.locale) == .orderedAscending }.map(\.0)
    }

    /// Every language matching `query`, sorted by its name in `current`.
    static func matching(_ query: String, in current: AppLanguage) -> [AppLanguage] {
        if PerfFlags.useOld { return all(in: current).filter { $0.matches(query, in: current) } }
        let cat = catalog(in: current)
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return cat.sorted }
        return cat.sorted.filter { cat.searchKeys[$0.code]?.contains(q) == true }
    }

    // MARK: The table

    private static let byCode = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })
    private static let tags = ["iw": "he", "jw": "jv", "zh-CN": "zh-Hans", "zh-TW": "zh-Hant", "pt": "pt-BR", "ndc-ZW": "ndc"]
    private static let aliases = ["he": "iw", "jv": "jw", "nb": "no", "nn": "no", "fil": "tl", "mni": "mni-Mtei"]
    private static let rightToLeft: Set<String> = ["ar", "iw", "fa", "fa-AF", "ur", "ps", "sd", "ug", "yi", "dv", "ckb", "pa-Arab", "ms-Arab", "bal", "bm-Nkoo"]

    static let all: [AppLanguage] = """
        ab:Abkhaz|ace:Acehnese|ach:Acholi|aa:Afar|af:Afrikaans|sq:Albanian|alz:Alur|am:Amharic|ar:Arabic|hy:Armenian|
        as:Assamese|av:Avar|awa:Awadhi|ay:Aymara|az:Azerbaijani|ban:Balinese|bal:Baluchi|bm:Bambara|bci:Baoulé|
        ba:Bashkir|eu:Basque|btx:Batak Karo|bts:Batak Simalungun|bbc:Batak Toba|be:Belarusian|bem:Bemba|bn:Bengali|
        bew:Betawi|bho:Bhojpuri|bik:Bikol|bs:Bosnian|br:Breton|bg:Bulgarian|bua:Buryat|yue:Cantonese|ca:Catalan|
        ceb:Cebuano|ch:Chamorro|ce:Chechen|ny:Chichewa|zh-CN:Chinese (Simplified)|zh-TW:Chinese (Traditional)|
        chk:Chuukese|cv:Chuvash|co:Corsican|crh:Crimean Tatar (Cyrillic)|crh-Latn:Crimean Tatar (Latin)|hr:Croatian|
        cs:Czech|da:Danish|fa-AF:Dari|dv:Dhivehi|din:Dinka|doi:Dogri|dov:Dombe|nl:Dutch|dyu:Dyula|dz:Dzongkha|
        en:English|eo:Esperanto|et:Estonian|ee:Ewe|fo:Faroese|fj:Fijian|tl:Filipino|fi:Finnish|fon:Fon|fr:French|
        fr-CA:French (Canada)|fy:Frisian|fur:Friulian|ff:Fulani|gaa:Ga|gl:Galician|ka:Georgian|de:German|el:Greek|
        gn:Guarani|gu:Gujarati|ht:Haitian Creole|cnh:Hakha Chin|ha:Hausa|haw:Hawaiian|iw:Hebrew|hil:Hiligaynon|
        hi:Hindi|hmn:Hmong|hu:Hungarian|hrx:Hunsrik|iba:Iban|is:Icelandic|ig:Igbo|ilo:Ilocano|id:Indonesian|
        iu-Latn:Inuktut (Latin)|iu:Inuktut (Syllabics)|ga:Irish|it:Italian|jam:Jamaican Patois|ja:Japanese|
        jw:Javanese|kac:Jingpo|kl:Kalaallisut|kn:Kannada|kr:Kanuri|pam:Kapampangan|kk:Kazakh|kha:Khasi|km:Khmer|
        cgg:Kiga|kg:Kikongo|rw:Kinyarwanda|ktu:Kituba|trp:Kokborok|kv:Komi|gom:Konkani|ko:Korean|kri:Krio|
        ku:Kurdish (Kurmanji)|ckb:Kurdish (Sorani)|ky:Kyrgyz|lo:Lao|ltg:Latgalian|la:Latin|lv:Latvian|lij:Ligurian|
        li:Limburgish|ln:Lingala|lt:Lithuanian|lmo:Lombard|lg:Luganda|luo:Luo|lb:Luxembourgish|mk:Macedonian|
        mad:Madurese|mai:Maithili|mak:Makassar|mg:Malagasy|ms:Malay|ms-Arab:Malay (Jawi)|ml:Malayalam|mt:Maltese|
        mam:Mam|gv:Manx|mi:Maori|mr:Marathi|mh:Marshallese|mwr:Marwadi|mfe:Mauritian Creole|chm:Meadow Mari|
        mni-Mtei:Meiteilon (Manipuri)|min:Minang|lus:Mizo|mn:Mongolian|my:Myanmar (Burmese)|
        nhe:Nahuatl (Eastern Huasteca)|ndc-ZW:Ndau|nr:Ndebele (South)|new:Nepalbhasa (Newari)|ne:Nepali|bm-Nkoo:NKo|
        no:Norwegian|nus:Nuer|oc:Occitan|or:Odia (Oriya)|om:Oromo|os:Ossetian|pag:Pangasinan|pap:Papiamento|ps:Pashto|
        fa:Persian|pl:Polish|pt:Portuguese (Brazil)|pt-PT:Portuguese (Portugal)|pa:Punjabi (Gurmukhi)|
        pa-Arab:Punjabi (Shahmukhi)|qu:Quechua|kek:Qʼeqchiʼ|rom:Romani|ro:Romanian|rn:Rundi|ru:Russian|
        se:Sami (North)|sm:Samoan|sg:Sango|sa:Sanskrit|sat-Latn:Santali (Latin)|sat:Santali (Ol Chiki)|
        gd:Scots Gaelic|nso:Sepedi|sr:Serbian|st:Sesotho|crs:Seychellois Creole|shn:Shan|sn:Shona|scn:Sicilian|
        szl:Silesian|sd:Sindhi|si:Sinhala|sk:Slovak|sl:Slovenian|so:Somali|es:Spanish|su:Sundanese|sus:Susu|
        sw:Swahili|ss:Swati|sv:Swedish|ty:Tahitian|tg:Tajik|ber-Latn:Tamazight|ber:Tamazight (Tifinagh)|ta:Tamil|
        tt:Tatar|te:Telugu|tet:Tetum|th:Thai|bo:Tibetan|ti:Tigrinya|tiv:Tiv|tpi:Tok Pisin|to:Tongan|lua:Tshiluba|
        ts:Tsonga|tn:Tswana|tcy:Tulu|tum:Tumbuka|tr:Turkish|tk:Turkmen|tyv:Tuvan|ak:Twi|udm:Udmurt|uk:Ukrainian|
        ur:Urdu|ug:Uyghur|uz:Uzbek|ve:Venda|vec:Venetian|vi:Vietnamese|war:Waray|cy:Welsh|wo:Wolof|xh:Xhosa|sah:Yakut|
        yi:Yiddish|yo:Yoruba|yua:Yucatec Maya|zap:Zapotec|zu:Zulu
        """.replacing("\n", with: "").split(separator: "|").map {
        let parts = $0.split(separator: ":", maxSplits: 1)
        return AppLanguage(code: String(parts[0]), englishName: String(parts[1]))
    }
}
