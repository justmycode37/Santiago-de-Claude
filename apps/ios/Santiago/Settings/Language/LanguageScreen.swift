import SwiftUI

/// Settings › Language: the ones that fit first, then every one, with a search over their names in any of them.
struct LanguageScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(LanguageStore.self) private var store
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let current = AppText.language
        let found = AppLanguage.all(in: current).filter { $0.matches(query, in: current) }
        GroupedList {
            if query.isEmpty {
                Section("Suggested") {
                    ForEach(AppLanguage.suggested(current: current, device: LanguageStore.deviceLanguages)) { row(
                        $0,
                        current
                    ) }
                }
            }
            if !found.isEmpty {
                Section {
                    ForEach(found) { row($0, current) }
                } header: {
                    Text("All languages")
                } footer: {
                    Text(
                        "Languages other than English, German, French and Italian are translated automatically by Google Translate. It gets the app’s own words, never a place, a name or what you type."
                    )
                }
            }
        }
        .overlay { if found.isEmpty { ContentUnavailableView(
            "No language found",
            systemImage: "globe",
            description: Text("Check the spelling, or search in English.")
        ) } }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(typeSize.isAccessibilitySize ? "Search" : "Search languages") // (more would be cut)
        )
        .autocorrectionDisabled()
        .safeAreaBar(edge: .bottom) { status }
        .navigationTitle(Text("Language"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ language: AppLanguage, _ current: AppLanguage) -> some View {
        let on = language == current, name = language.name(in: current), own = language.ownName
        return Button {
            if !on { Haptics.play(.select) }
            settings.settings.language = language.code
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).foregroundStyle(.primary)
                    if let own, AppLanguage.fold(own) != AppLanguage.fold(name) {
                        Text(verbatim: own).font(.footnote).foregroundStyle(.secondary).environment(
                            \.locale,
                            language.locale
                        )
                    }
                }
                Spacer()
                if on {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.accentInk)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// How far the words of a new language are, or that they did not come.
    @ViewBuilder private var status: some View {
        switch store.state {
        case .ready: EmptyView()
        case .loading(let part):
            HStack(spacing: 12) {
                ProgressView(value: part).progressViewStyle(.circular).controlSize(.small)
                Text("Translating …").font(.subheadline)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect()
            .padding(.bottom, 8)
        case .failed:
            Text(
                "Translations can’t be loaded right now, so some text is still in English. The app tries again by itself."
            )
            .font(.footnote)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(in: .rect(cornerRadius: 22))
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }
}
