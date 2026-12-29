import Foundation

/// Whose photo a place's card shows, and the page that tells more: of a file of Wikimedia Commons its own page there, with its author and its
/// licence (which ask to be named); of any other (OpenStreetMap's `image=`) the website it is on, with the picture itself.
nonisolated struct PhotoCredit: Equatable, Sendable {
    let name: String
    let page: URL

    init?(photo: String) {
        guard let url = URL(string: photo), url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              !host.isEmpty else { return nil }
        if let file = Self.commonsFile(host: host, path: url.path(percentEncoded: true)),
           let page = URL(string: "https://commons.wikimedia.org/wiki/File:" + file)
        {
            (name, self.page) = ("Wikimedia Commons", page)
        } else {
            (name, page) = (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, url)
        }
    }

    /// The file's name as it stands in the address, still encoded: ".../wiki/Special:FilePath/Zytglogge%20Bern.jpg",
    /// ".../wikipedia/commons/a/ab/Zytglogge.jpg", ".../wikipedia/commons/thumb/a/ab/Zytglogge.jpg/400px-Zytglogge.jpg".
    private static func commonsFile(host: String, path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        switch host {
        case "commons.wikimedia.org", "commons.m.wikimedia.org":
            guard parts.count >= 2, parts[0] == "wiki" else { return nil }
            let page = parts[1].replacingOccurrences(of: "%3A", with: ":", options: .caseInsensitive)
            if page == "Special:FilePath" { return parts.count == 3 ? parts[2] : nil }
            return parts.count == 2 && page.hasPrefix("File:") && page.count > 5 ? String(page.dropFirst(5)) : nil
        case "upload.wikimedia.org":
            guard parts.starts(with: ["wikipedia", "commons"]) else { return nil }
            if parts.count == 5, parts[2].count == 1 { return parts[4] }
            return parts.count == 7 && parts[2] == "thumb" ? parts[5] : nil
        default: return nil
        }
    }
}
