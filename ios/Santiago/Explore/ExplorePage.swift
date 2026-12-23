import SwiftUI

/// Explore: what is good for today, and the ways into skiing, hiking and events (docs/layout.md, "Explore").
struct ExplorePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        PageFrame("Explore") {
            LazyVGrid(columns: [GridItem(spacing: 12), GridItem()], spacing: 12) {
                tile("Hiking", "figure.hiking") { app.open(addons.isEnabled(.hiking) ? .outdoor(.hikes) : .addons) }
                tile("Events", "calendar") { app.open(addons.isEnabled(.events) ? .events : .addons) }
            }
        }
    }

    private func tile(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.headline)
                Image(systemName: symbol).font(.title3).foregroundStyle(Palette.accentInk)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(PressFade())
    }
}
