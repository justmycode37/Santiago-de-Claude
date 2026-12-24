import SwiftUI

/// An event's picture, over its category's symbol until it is there. Only for an event that has one: few do, as an organiser's
/// picture needs their permission (scripts/build-events-json.mjs).
struct EventPicture: View {
    let event: CommunityEvent
    var glyph: CGFloat = 24

    var body: some View {
        Rectangle()
            .fill(.fill.tertiary)
            .overlay {
                Image(systemName: event.cat.symbol).font(.system(size: glyph, weight: .regular)).foregroundStyle(.secondary)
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
