import Foundation

/// OpenStreetMap separates several values of a tag with ";" ("+41 31 000 00 00; +41 79 …"): a phone number or a website
/// is the first of them (src/places.ts `firstValue`, `telHref`).
nonisolated enum ContactText {
    static func first(_ value: String?) -> String {
        (value ?? "").split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }

    /// The link that calls the first number; nil when there is no digit in it.
    static func telURL(_ phone: String?) -> URL? {
        let n = first(phone).filter { ("0"..."9").contains($0) || $0 == "+" }
        return n.contains(where: { $0 != "+" }) ? URL(string: "tel:" + n) : nil
    }

    /// The first website, with a scheme; nil when there is none or it is not a web address.
    static func webURL(_ website: String?) -> URL? {
        let u = withScheme(first(website))
        guard let url = URL(string: u), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    /// "migros.ch", as the link is written.
    static func host(_ url: URL) -> String {
        let h = url.host() ?? url.absoluteString
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    static func withScheme(_ u: String) -> String {
        u.isEmpty ? "" : u.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil ? u : "https://" + u
    }
}
