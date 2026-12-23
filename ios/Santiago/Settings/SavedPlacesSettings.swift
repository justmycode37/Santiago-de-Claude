import SwiftUI

/// Settings › Saved places: Home, Work and the starred ones, removed here with a swipe.
struct SavedPlacesSettings: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        let list = search.saved.list
        List {
            Section {
                ForEach(list) { place in
                    SettingLabel(title: "\(place.label)", note: place.role == .fav ? nil : LocalizedStringKey(place.role.name),
                                 symbol: place.role == .home ? "house.fill" : place.role == .work ? "briefcase.fill" : "star.fill", color: place.role == .fav ? .sun : .navy)
                }
                .onDelete { for i in $0 { search.saved.remove(list[i].id) } }
            } footer: {
                if !list.isEmpty { Text("Home, Work and the places you star. Kept on this device; clearing the search history keeps them.") }
            }
        }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView("No saved places", systemImage: "star", description: Text("Set Home and Work above the departures, or star a place on its card."))
            }
        }
        .navigationTitle(Text("Saved places"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
