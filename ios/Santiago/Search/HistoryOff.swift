import SwiftUI

/// Whichever screen switches it off: what is said now with its "Undo" goes too.
struct HistoryOff: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(SearchStore.self) private var search

    var body: some View {
        Color.clear.onChange(of: settings.settings.searchHistory) { _, isOn in
            if !isOn { search.closeNotice() }
        }
    }
}
