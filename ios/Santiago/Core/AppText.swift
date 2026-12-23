import Foundation
import Observation
import Synchronization

/// Where the app's words are looked up: the strings of the language it is in. `Text("…")`, `Button("…")`,
/// `String(localized: "…")` and the others read it (Design/LocalizedControls.swift), so a view that shows a word is drawn
/// again as soon as the language changes. Settings › Language sets it (Settings/Language/LanguageStore.swift).
nonisolated final class AppText: Observable, @unchecked Sendable {
    struct Table: Sendable {
        var language: AppLanguage
        /// A folder of strings files: `de.lproj` of the app, or the one written with Google's answers.
        var bundle: Bundle
        /// How dates and numbers are written.
        var locale: Locale

        init(language: AppLanguage, bundle: Bundle) {
            (self.language, self.bundle, locale) = (language, bundle, language.formats())
        }
    }

    static let shared = AppText()
    static var bundle: Bundle { shared.table.bundle }
    static var language: AppLanguage { shared.table.language }
    static var locale: Locale { shared.table.locale }

    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    private var stored: Table
    private let stringCache = Mutex<(url: URL, map: [String: String])?>(nil)

    /// Starts in the language of the saved settings, so the first screen is in it already.
    private init() {
        struct Saved: Decodable { var language: String? }
        let saved: Saved?
        if let data = UserDefaults.standard.data(forKey: "santiago.settings.v1"),
           (PerfFlags.useOld || (data.count > 2 && data.range(of: Data("\"language\"".utf8)) != nil)) {
            saved = try? JSONDecoder().decode(Saved.self, from: data)
        } else {
            saved = nil
        }
        let language = AppLanguage.effective(saved?.language, device: Locale.preferredLanguages)
        stored = Table(language: language, bundle: LanguageFiles.standard.bundle(language))
    }

    var table: Table {
        get {
            registrar.access(self, keyPath: \.table)
            return lock.withLock { stored }
        }
        set {
            if !PerfFlags.useOld {
                let same = lock.withLock { stored.language == newValue.language && stored.bundle.bundleURL == newValue.bundle.bundleURL }
                if same { return }
            }
            registrar.withMutation(of: self, keyPath: \.table) { lock.withLock { stored = newValue } }
        }
    }
}

/// The strings of the languages on this device: the app's own four, and what Google answered for the others.
nonisolated struct LanguageFiles: Sendable {
    var folder: URL

    static let standard = LanguageFiles(folder: URL.applicationSupportDirectory.appending(path: "Languages", directoryHint: .isDirectory))

    /// The folder of the language's strings: for one that is not the app's own and has not come yet, English.
    func bundle(_ language: AppLanguage) -> Bundle {
        if !language.isOwn, let url = written(language).last, let bundle = Bundle(url: url) { return bundle }
        let code = language.isOwn ? language.code : "en"
        return Bundle.main.url(forResource: code, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? .main
    }

    /// The answers by what was asked.
    func texts(_ language: AppLanguage) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: answers(language)))) ?? [:]
    }

    /// Keeps the answers and writes the strings files. (A bundle reads its files once, so each time it is a new folder; the
    /// one before stays for the texts still on screen.)
    func save(_ texts: [String: String], _ strings: [AppString], _ language: AppLanguage) throws {
        let old = written(language)
        let number = (old.last.flatMap { Int($0.deletingPathExtension().lastPathComponent) } ?? 0) + 1
        try TranslationText.write(strings, texts: texts, to: home(language).appending(path: "\(number).lproj", directoryHint: .isDirectory))
        try JSONEncoder().encode(texts).write(to: answers(language), options: .atomic)
        for url in old.dropLast() { try? FileManager.default.removeItem(at: url) }
    }

    /// Only the language in use is kept.
    func removeOthers(than language: AppLanguage) {
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.lastPathComponent != language.code {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func home(_ l: AppLanguage) -> URL { folder.appending(path: l.code, directoryHint: .isDirectory) }
    private func answers(_ l: AppLanguage) -> URL { home(l).appending(path: "answers.json") }
    private func written(_ l: AppLanguage) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: home(l), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "lproj" }
            .sorted { (Int($0.deletingPathExtension().lastPathComponent) ?? 0) < (Int($1.deletingPathExtension().lastPathComponent) ?? 0) }
    }
}

nonisolated extension AppText {
    /// A text of the app that is only known at run time (a kind of place, a tag), in the language of Settings.
    static func string(_ key: String) -> String {
        let b = bundle
        if PerfFlags.useOld { return b.localizedString(forKey: key, value: key, table: nil) }
        let url = b.bundleURL
        if let hit = shared.stringCache.withLock({ $0?.url == url ? $0?.map[key] : nil }) { return hit }
        let resolved = b.localizedString(forKey: key, value: key, table: nil)
        shared.stringCache.withLock { slot in
            if slot?.url != url { slot = (url, [key: resolved]) }
            else {
                if slot!.map.count > 4096 { slot!.map.removeAll(keepingCapacity: true) }
                slot!.map[key] = resolved
            }
        }
        return resolved
    }
}
