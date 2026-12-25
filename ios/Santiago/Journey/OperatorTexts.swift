import NaturalLanguage
import Observation
import SwiftUI
import Translation

/// What the operators write about a disruption, in the language of the app. The iPhone translates it itself: no text leaves the device.
/// Where it has both languages that happens at once; where it does not, "Translate" opens the system's own sheet, which can fetch them.
@Observable
final class OperatorTexts {
    static let shared = OperatorTexts()

    /// `nil`: the iPhone does not know one of the two languages at all. `.some(nil)`: it would have to fetch them first.
    typealias Translator = (_ text: String, _ from: Locale.Language, _ to: Locale.Language) async -> String??

    private struct Key: Hashable { var text: String, to: String }
    private enum State { case translated(String), needsLanguages, asWritten }
    private var known = Limited<Key, State>(300)
    /// Being translated: the same notice stands on many rows, and whoever asks meanwhile waits for the one answer.
    @ObservationIgnored private var coming: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private let translator: Translator

    /// (written out, not a default value of `translator`: the compiler does not get through that one together with `shared`)
    convenience init() { self.init(translator: OperatorTexts.onDevice) }
    init(translator: @escaping Translator) { self.translator = translator }

    /// The operators write in the languages of the country, or in English. (Off the main actor: the first time the system loads what it knows of them.)
    @concurrent nonisolated static func language(of text: String) async -> NLLanguage? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.german, .french, .italian, .english]
        r.processString(text)
        return r.dominantLanguage
    }

    /// (by its whole tag: Chinese is written in two ways)
    private static var target: Locale.Language { Locale.Language(identifier: AppText.language.tag) }
    private func key(_ text: String) -> Key { Key(text: text, to: AppText.language.tag) }

    /// The translation once there is one, else as it was written.
    func shown(_ text: String) -> String { if case .translated(let t) = known[key(text)] { t } else { text } }
    func isTranslated(_ text: String) -> Bool { shown(text) != text }
    /// In another language, which the iPhone would have to fetch.
    func needsLanguages(_ text: String) -> Bool { if case .needsLanguages = known[key(text)] { true } else { false } }

    func translate(_ text: String) async {
        let key = key(text), to = Self.target
        switch known[key] {
        case .translated, .asWritten: return
        default: break
        }
        // (a task of its own: a row that scrolls away does not end it for the others)
        let task = coming[key] ?? Task {
            known[key] = await state(of: text, in: to)
            coming[key] = nil
        }
        coming[key] = task
        await task.value
    }
    private func state(of text: String, in to: Locale.Language) async -> State {
        guard let from = await Self.language(of: text), from.rawValue != to.languageCode?.identifier else { return .asWritten }
        return switch await translator(text, Locale.Language(identifier: from.rawValue), to) {
        case .some(.some(let t)): .translated(t)
        case .some(.none): .needsLanguages
        case .none: .asWritten
        }
    }

    #if DEBUG
    /// As if the iPhone had translated it (scenes: a simulator has no languages to translate with).
    func pretend(_ text: String, says: String) { known[key(text)] = .translated(says) }
    #endif

    static func onDevice(_ text: String, _ from: Locale.Language, _ to: Locale.Language) async -> String?? {
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed: return .some(try? await TranslationSession(installedSource: from, target: to).translate(text).targetText)
        case .supported: return .some(nil)
        default: return nil
        }
    }
}

/// An operator's text, with the way to its translation or back to how it was written.
struct OperatorText: View {
    let text: String
    @State private var texts = OperatorTexts.shared
    @State private var showsOriginal = false
    @State private var isAsking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: showsOriginal ? text : texts.shown(text)).fixedSize(horizontal: false, vertical: true)
            if texts.needsLanguages(text) {
                small("Translate") { isAsking = true }
            } else if texts.isTranslated(text) {
                small(showsOriginal ? "Show translation" : "Show original") { showsOriginal.toggle() }
            }
        }
        .task(id: "\(AppText.locale.identifier)|\(text)") { await texts.translate(text) }
        .translationPresentation(isPresented: $isAsking, text: text)
        // (the languages may be there now)
        .onChange(of: isAsking) { _, asks in if !asks { Task { await texts.translate(text) } } }
    }

    private func small(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.words)
        .padding(.vertical, -6) // (a finger's height, without the room for it)
    }
}
