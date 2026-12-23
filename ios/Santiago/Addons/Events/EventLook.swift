import SwiftUI

/// Of the markers on the map.
extension EventKind {
    var color: MapColor {
        switch self {
        case .language, .legal, .jobs: return .navy
        case .food, .health: return .tang
        case .workshop, .community: return .rose
        case .sport, .kids: return .sun
        }
    }
}

/// An event's picture, over its category's glyph until it is there (and where there is none).
struct EventPicture: View {
    let event: CommunityEvent
    var glyph: CGFloat = 24

    var body: some View {
        Rectangle()
            .fill(Color(.secondarySystemFill))
            .overlay {
                Image(systemName: event.cat.symbol).font(.system(size: glyph)).foregroundStyle(.secondary)
            }
            .overlay {
                if let url = event.imageURL {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
