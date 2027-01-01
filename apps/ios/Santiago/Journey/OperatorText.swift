import SwiftUI
import Translation

extension OperatorTexts {
    static let shared = OperatorTexts(translator: onDevice)

    static func onDevice(_ text: String, _ from: Locale.Language, _ to: Locale.Language) async -> String?? {
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed: return .some(try? await TranslationSession(installedSource: from, target: to).translate(text)
                .targetText)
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
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.accentInk).frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.words)
        .padding(.vertical, -6) // (a finger's height, without the room for it)
    }
}
