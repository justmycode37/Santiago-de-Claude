import Foundation

/// What iOS noted about how the app ended, in a few files on this iPhone (`CrashListener` puts them here). Nothing sends them: Settings › About shares them
/// by hand.
nonisolated struct CrashShelf: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        /// Where in the program it ended.
        case crash
        /// The main thread stood still for long: a sign of what comes before iOS ends an app.
        case hang
        /// How many times iOS ended it for its memory, for standing still … Such an end leaves no `crash`.
        case ends

        /// So many are kept, the newest.
        var most: Int { self == .crash ? 5 : 2 }
    }
    /// One larger than this is not kept, bytes.
    static let largest = 4_000_000

    let folder: URL

    /// (the same one given twice is kept once)
    func keep(_ json: Data, _ kind: Kind, at: Date) {
        guard !json.isEmpty, json.count <= Self.largest else { return }
        var folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let seconds = min(max(at.timeIntervalSince1970, 0), 9_999_999_999)
        try? json.write(
            to: folder.appending(path: String(format: "%010.0f-%@-%d.json", seconds, kind.rawValue, json.count)),
            options: .atomic
        )
        for k in Kind
            .allCases { for old in files(k).dropFirst(k.most) { try? FileManager.default.removeItem(at: old) } }
    }

    /// The newest first.
    func files(_ kind: Kind) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.contains("-\(kind.rawValue)-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// The app has ended as it should not have. (That it stood still once is no reason to offer a report.)
    var hasReport: Bool { !files(.crash).isEmpty || !files(.ends).isEmpty }

    /// All of it as one file to share.
    /// - Parameter lines: what the app knows itself
    func report(_ lines: [String]) throws -> Data {
        var all: [String: Any] = ["app": lines]
        for k in Kind
            .allCases
        {
            all[k.rawValue] = files(k)
                .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
        }
        return try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys])
    }

    /// Whether iOS counted an end that should not be. (`MXAppExitMetric` as JSON. That it ends an app in the background when others need the memory is usual.)
    static func isUnusual(_ ends: Data) -> Bool {
        let usual: Set = ["cumulativeNormalAppExitCount", "cumulativeMemoryPressureExitCount"]
        func counts(_ v: Any) -> Bool {
            (v as? [String: Any])?
                .contains { key, v in
                    !usual.contains(key) && ((v as? NSNumber).map { $0.doubleValue > 0 } ?? counts(v))
                } ?? false
        }
        return (try? JSONSerialization.jsonObject(with: ends)).map(counts) ?? false
    }
}
