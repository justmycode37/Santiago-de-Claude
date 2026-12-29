import SwiftUI

/// An event's picture, over its category's symbol until it is there. Only for an event that has one: few do, as an organiser's
/// picture needs their permission (scripts/build-events-json.mjs).
struct EventPicture: View {
    let event: CommunityEvent
    /// What its longer side needs, to fill the frame.
    let points: CGFloat
    var glyph: CGFloat = 24

    var body: some View {
        Rectangle()
            .fill(.fill.tertiary)
            .overlay {
                Image(systemName: event.cat.symbol).font(.system(size: glyph, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            .overlay {
                if let url = event.imageURL {
                    PlaceImage(url: url, points: points) { $0.resizable().scaledToFill() } placeholder: { _ in
                        Color.clear
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
