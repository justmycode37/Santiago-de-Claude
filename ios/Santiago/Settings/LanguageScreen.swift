import SwiftUI

/// Settings › Language: the device's language or one of the four the app is translated into.
struct LanguageScreen: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        List {
            Section {
                row(title: Text("Device language"), selected: store.settings.language == nil || AppLanguage.of(store.settings.language) == nil) {
                    store.settings.language = nil
                }
            } footer: {
                Text("The app follows the language of this device when it has been translated into it, and is in English otherwise.")
            }
            Section("All languages") {
                ForEach(AppLanguage.allCases) { language in
                    row(title: Text(verbatim: language.nativeName),
                        selected: AppLanguage.of(store.settings.language) == language) {
                        store.settings.language = language.rawValue
                    }
                }
            }
            Section {
            } footer: {
                Text("Stop, line and place names stay as written on the signs. A few screens are in English only for now.")
            }
        }
        .navigationTitle("Language")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(title: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                title.foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.accentInk).fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
