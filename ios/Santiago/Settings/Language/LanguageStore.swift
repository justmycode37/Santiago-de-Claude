import Foundation
import Observation
import SwiftUI

/// Puts the app into the language of Settings, at once. The words of a language that is not the app's own are asked of
/// Google Translate, all of them the first time it is chosen and only the new ones after an update, and kept on the device.
@Observable
final class LanguageStore {
    enum State: Equatable { case ready, loading(Double), failed }

    private(set) var state: State = .ready
    @ObservationIgnored private let files: LanguageFiles
    @ObservationIgnored private let shelf: LanguageShelf
    /// The texts to ask for; nil for the app's (`appStrings`).
    @ObservationIgnored private let given: [AppString]?
    @ObservationIgnored private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The language whose words did not all come, and how often they were asked for in vain.
    @ObservationIgnored private var missing: AppLanguage?
    @ObservationIgnored private var failures = 0
    /// How often Google's answer to a text was empty. After `emptyTries` it stays English, until the next start.
    @ObservationIgnored private var empties: [String: Int] = [:]
    /// The pause runs that the texts with an empty answer are given: `woke()` does not cut it short.
    @ObservationIgnored private var restsAfterEmpty = false
    @ObservationIgnored private var connection: ConnectionWatch?
    @ObservationIgnored private let customReachable: (() -> Bool)?
    @ObservationIgnored private let sleep: (Duration) async throws -> Void

    private nonisolated static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// Asked again after this long when an answer did not come: 20 s, then twice as long each time, up to an hour.
    static func pause(after failures: Int) -> Duration { .seconds(min(3600, 20 * pow(2, Double(max(1, failures) - 1)))) }
    static let emptyTries = 5

    /// - Parameter isReachable: the phone is online and the app in sight; without that nothing is asked again until `woke()`
    init(files: LanguageFiles = .standard, strings: [AppString]? = nil, send: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil,
         isReachable: (() -> Bool)? = nil, sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.files = files
        shelf = LanguageShelf(files: files)
        self.sleep = sleep
        customReachable = isReachable
        given = strings
        self.send = send ?? { try await Self.defaultSession.data(for: $0) }
    }

    private func isReachable() -> Bool {
        if let customReachable { return customReachable() }
        return ensureConnection().isOnline != false && UIApplication.shared.applicationState != .background
    }

    @discardableResult
    private func ensureConnection() -> ConnectionWatch {
        if let connection { return connection }
        let watch = ConnectionWatch()
        watch.cameBack = { [weak self] in self?.woke() }
        connection = watch
        return watch
    }

    /// Every text of the app (scripts/build-string-catalog.mjs writes the list). Read when a language that is not the app's own is loaded, not before.
    nonisolated static let appStrings: [AppString] = Bundle.main.url(forResource: "app-strings", withExtension: "json")
        .flatMap { try? JSONDecoder().decode([AppString].self, from: Data(contentsOf: $0)) } ?? []

    /// The language of Settings changed, or the app starts.
    func use(_ code: String?) {
        let language = AppLanguage.effective(code, device: Self.deviceLanguages)
        work?.cancel()
        (missing, failures, empties) = (nil, 0, [:])
        AppText.shared.table = .init(language: language, bundle: files.bundle(language))
        guard !language.isOwn else { state = .ready; return }
        ask(language)
    }

    /// The app is in sight again, or the phone online: what did not come is asked for at once.
    func woke() { if let missing, !restsAfterEmpty, isReachable() { ask(missing) } }

    private func ask(_ language: AppLanguage) {
        if customReachable == nil { ensureConnection() }
        work?.cancel()
        (missing, restsAfterEmpty) = (nil, false)
        work = Task { [weak self] in
            while !Task.isCancelled, let self {
                let came = await load(language)
                if came == .all || Task.isCancelled { return }
                (missing, restsAfterEmpty) = (language, came == .someEmpty)
                failures += 1
                try? await sleep(Self.pause(after: failures))
                guard !Task.isCancelled else { return }
                restsAfterEmpty = false
                guard isReachable() else { return } // (`woke()` goes on)
                missing = nil
            }
        }
    }

    private enum Came { case all, someEmpty, notAll }

    /// Asks for what is missing.
    private func load(_ language: AppLanguage) async -> Came {
        let send = send
        let (kept, strings, bundle, isWritten) = await shelf.kept(language, given)
        guard !Task.isCancelled else { return .all }
        var texts = TranslationText.tidy(kept, language), isSaved = true
        // (kept by a version that did not tidy them, or that ended before their folder was whole)
        if texts != kept || !texts.isEmpty && !isWritten { isSaved = await show(texts, strings, language) }
        else { use(bundle, for: language) } // (a newer one than `use(_:)` found, when it was still being written)
        guard !Task.isCancelled else { return .all }
        var empty = Set<String>()
        // (a second round for the few whose answer lost a number; not for the empty ones, which Google sends when it is asked much)
        for _ in 0..<2 {
            let missing = TranslationText.missing(strings, texts: texts).filter { !empty.contains($0) && empties[$0, default: 0] < Self.emptyTries }
            guard !missing.isEmpty else { break }
            state = .loading(0)
            var queue = TranslationText.batches(missing)[...], done = 0, failed = false, shown = ContinuousClock.now
            await withTaskGroup(of: [String: String]?.self) { group in
                func next() {
                    guard let batch = queue.popFirst() else { return }
                    group.addTask {
                        guard let (data, response) = try? await send(TranslationText.request(batch, to: language)),
                              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                              let answers = TranslationText.answers(data, count: batch.count) else { return nil }
                        return Dictionary(zip(batch, answers)) { a, _ in a }
                    }
                }
                for _ in 0..<3 { next() }
                for await answers in group {
                    guard !Task.isCancelled else { group.cancelAll(); return }
                    guard let answers else { failed = true; group.cancelAll(); break }
                    let tidy = TranslationText.tidy(answers, language)
                    for text in answers.keys where tidy[text] == nil {
                        empty.insert(text)
                        empties[text, default: 0] += 1
                    }
                    texts.merge(tidy) { _, new in new }
                    done += answers.count
                    state = .loading(Double(done) / Double(missing.count))
                    if done == missing.count || shown.duration(to: .now) > .seconds(1) {
                        isSaved = await show(texts, strings, language)
                        shown = .now
                    }
                    next()
                }
            }
            guard !Task.isCancelled else { return .all }
            if failed { state = .failed; return .notAll }
        }
        guard isSaved else { state = .failed; return .notAll }
        state = .ready
        // (nobody chooses another language between the look at `isCancelled` and this: both are on the main actor)
        let others = files.setAsideOthers(than: language)
        if !others.isEmpty { Task.detached(priority: .utility) { for url in others { try? FileManager.default.removeItem(at: url) } } }
        return empty.contains { empties[$0, default: 0] < Self.emptyTries } ? .someEmpty : .all
    }

    /// False where they could not be kept, on a full disk: what was there before stays in use.
    private func show(_ texts: [String: String], _ strings: [AppString], _ language: AppLanguage) async -> Bool {
        let (isSaved, bundle) = await shelf.save(texts, strings, language)
        if !Task.isCancelled { use(bundle, for: language) }
        return isSaved
    }

    /// (the same folder again would only draw everything anew)
    private func use(_ bundle: Bundle, for language: AppLanguage) {
        guard AppText.language != language || AppText.bundle.bundlePath != bundle.bundlePath else { return }
        AppText.shared.table = .init(language: language, bundle: bundle)
    }

    // MARK: The system's part

    /// What iOS has for this app as it was last seen or written here; what iOS has.
    private static let ours = "santiago.language.system", system = "AppleLanguages"

    /// The device's languages, whatever the app was told to use.
    static var deviceLanguages: [String] { globalLanguages ?? Locale.preferredLanguages }

    /// The iPhone's own list. `Locale.preferredLanguages` starts with what `syncSystem` chose for this app, so without this a
    /// return to the device's language would stay with the last one.
    static var globalLanguages: [String]? {
        // (the global domain by any other way of asking, `persistentDomain` or `CFPreferencesCopyValue`, is empty for an app)
        CFPreferencesCopyAppValue(system as CFString, kCFPreferencesAnyApplication) as? [String]
    }

    /// Tells the system too, for what it draws in the app itself (the map's labels, its share sheet and calendar): from the
    /// next start on. When the language was changed for this app in the iPhone's Settings, that is the choice (`AppLanguage.sync`).
    /// - Parameter domain: the app's own defaults, without the iPhone's list behind them
    static func syncSystem(_ settings: SettingsStore, defaults: UserDefaults = .standard, domain: String = Bundle.main.bundleIdentifier ?? "") {
        let now = (defaults.persistentDomain(forName: domain)?[system] as? [String])?.first
        switch AppLanguage.sync(chosen: settings.settings.language, system: now, known: defaults.string(forKey: ours)) {
        case .nothing: break
        case .take(let code):
            defaults.set(now, forKey: ours)
            settings.settings.language = code
        case .tell(let tag):
            defaults.set(tag.map { [$0] }, forKey: system)
            defaults.set(tag, forKey: ours)
        }
    }
}

/// Reads and writes the languages' folders one after the other: when a language is chosen again while its last words are still
/// being written, it is read after that.
private actor LanguageShelf {
    private let files: LanguageFiles
    init(files: LanguageFiles) { self.files = files }

    /// What is kept of the language, all texts there are, the strings files, and whether they hold what is kept.
    func kept(_ language: AppLanguage, _ given: [AppString]?) -> ([String: String], [AppString], Bundle, Bool) {
        (files.texts(language), given ?? LanguageStore.appStrings, files.bundle(language), files.isWritten(language))
    }

    func save(_ texts: [String: String], _ strings: [AppString], _ language: AppLanguage) -> (Bool, Bundle) {
        let isSaved = (try? files.save(texts, strings, language)) != nil
        return (isSaved, files.bundle(language))
    }
}

/// The language of Settings for all that is below: the words, the formats of dates and numbers, the direction of writing.
struct AppLanguageRoot: ViewModifier {
    let settings: SettingsStore
    @State private var store = StartBench.span("language_store_init") { LanguageStore() }
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let language = AppText.language
        content
            .environment(store)
            .environment(\.locale, AppText.locale)
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
            .onChange(of: settings.settings.language, initial: true) { old, code in
                StartBench.span("language_sync_use") {
                    if old == code { LanguageStore.syncSystem(settings) } // the start
                    store.use(settings.settings.language)
                    if old != code { LanguageStore.syncSystem(settings) }
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { store.woke() } }
            .onChange(of: language.isRightToLeft, initial: true) { _, rtl in
                // what UIKit draws (navigation bars, alerts, the sheet's own controls)
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    scene.traitOverrides.layoutDirection = rtl ? .rightToLeft : .leftToRight
                }
            }
    }
}
