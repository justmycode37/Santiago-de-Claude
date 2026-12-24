import SwiftUI

/// Settings › Language (`#langPage`, src/translate.ts): the ones that fit first, then every one, with a search over their names in any of them.
struct LanguageScreen: View {
    /// The page it goes back to.
    var back = Text("Settings")
    @Environment(SettingsStore.self) private var settings
    @Environment(LanguageStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var isTyping: Bool
    /// Tapped, and the page about to close.
    @State private var chosen: Task<Void, Never>?

    var body: some View {
        let current = AppText.language
        let found = AppLanguage.all(in: current).filter { $0.matches(query, in: current) }
        SetPage(Text("Language"), back: back,
                note: Text("Languages other than English, German, French and Italian are translated automatically by Google Translate. It gets the app’s own words, never a place, a name or what you type.")) {
            find
        } content: {
            status
            if query.isEmpty {
                SetHead("Suggested")
                list(AppLanguage.suggested(current: current, device: LanguageStore.deviceLanguages), current)
            }
            SetHead("All languages")
            if found.isEmpty { SetFoot("No language found.").padding(.top, -8) } else { list(found, current) }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    /// `.lang-find`
    private var find: some View {
        TextField(text: $query, prompt: Text("Search languages").foregroundStyle(Palette.barSecondary)) { Text("Search languages") }
            .type(17).foregroundStyle(Palette.barText)
            .focused($isTyping)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            .padding(EdgeInsets(top: 0, leading: 38, bottom: 0, trailing: 12))
            .frame(minHeight: 44)
            .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 12, style: .circular))
            .overlay { if isTyping { RoundedRectangle(cornerRadius: 12, style: .circular).inset(by: -1).stroke(Palette.userBlue, lineWidth: 2) } }
            .overlay(alignment: .leading) { Icon(WebIcon.Bar.find,size: 18, line: 2.4).foregroundStyle(Palette.barSecondary).padding(.leading, 10) }
            .contentShape(Rectangle())
            .onTapGesture { isTyping = true }
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .background(Palette.spBg)
            .padding(.horizontal, -16)
    }

    private func list(_ languages: [AppLanguage], _ current: AppLanguage) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(languages) { l in
                row(l, current).overlay(alignment: .top) { if l != languages.first { Palette.hair.frame(height: 1).padding(.leading, 16) } }
            }
        }
        .padding(.vertical, 4)
        .background(Palette.spCard, in: RoundedRectangle(cornerRadius: 20, style: .circular))
    }

    private func row(_ language: AppLanguage, _ current: AppLanguage) -> some View {
        let on = language == current, name = language.name(in: current), own = language.ownName
        return Button { choose(language) } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).type(17, line: 21.25).foregroundStyle(Palette.barText)
                    if let own, AppLanguage.fold(own) != AppLanguage.fold(name) {
                        Text(verbatim: own).type(13, line: 17.55).foregroundStyle(Palette.barSecondary).environment(\.locale, language.locale)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(WebIcon.K.check,size: 22, line: 2.6).foregroundStyle(Palette.accentInk).opacity(on ? 1 : 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The tick is seen on it before the page closes.
    private func choose(_ language: AppLanguage) {
        isTyping = false
        settings.settings.language = language.code
        chosen?.cancel()
        chosen = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { dismiss() }
        }
    }

    /// How far the words of a new language are, or that they did not come.
    @ViewBuilder private var status: some View {
        switch store.state {
        case .ready: EmptyView()
        case .loading: SetFoot("Translating …")
        case .failed: SetFoot("Translations can’t be loaded right now, so some text is still in English. The app tries again by itself.")
        }
    }
}