import SwiftUI

/// One row of shortcuts above the recent searches: Home, Work, then the places you starred. Home and Work offer to be
/// set until they are (src/app/saved-places-ui.ts).
struct SavedPlacesBar: View {
    @Environment(SearchStore.self) private var search

    static func icon(for role: SavedRole) -> SearchIcon {
        switch role {
        case .home: return SearchIcon(symbol: "house.fill", tint: .navy)
        case .work: return SearchIcon(symbol: "briefcase.fill", tint: .navy)
        case .fav: return SearchIcon(symbol: "star.fill", tint: .sun)
        }
    }

    var body: some View {
        let saved = search.saved
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([SavedRole.home, .work], id: \.self) { role in
                    if let s = saved.get(role) {
                        chip(Self.icon(for: role), role.name, caption: s.label == role.name ? nil : s.label) { search.pick(saved: s) }
                            .contextMenu {
                                Button("Change", systemImage: "pencil") { search.startAssigning(role) }
                                Button("Remove", systemImage: "trash", role: .destructive) { saved.remove(s.id) }
                            }
                    } else {
                        chip(Self.icon(for: role), role == .home ? "Set home" : "Set work", dashed: true) { search.startAssigning(role) }
                    }
                }
                ForEach(saved.list.filter { $0.role == .fav }) { s in
                    chip(Self.icon(for: .fav), s.label) { search.pick(saved: s) }
                        .contextMenu {
                            Button("Remove", systemImage: "star.slash", role: .destructive) { saved.remove(s.id) }
                        }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func chip(_ icon: SearchIcon, _ title: String, caption: String? = nil, dashed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SearchIconView(icon: icon, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                    if let caption { Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .foregroundStyle(dashed ? Palette.accentInk : Color.primary)
            .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
            .background(Color(.secondarySystemFill), in: Capsule())
            .overlay { if dashed { Capsule().strokeBorder(Palette.accentInk.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) } }
        }
        .buttonStyle(.plain)
    }
}
