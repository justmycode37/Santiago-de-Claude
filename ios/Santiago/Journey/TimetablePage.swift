import SwiftUI

/// The timetable (docs/layout.md): "Where to?" from Now and Explore. The trip's two ends, when and by what, and under them the connections;
/// one opens as a page of its own.
struct TimetablePage: View {
    var body: some View {
        JourneysScreen(isPage: true)
    }
}

/// The trip's ends on the page, on a card in place of the map's glass.
struct TimetableForm: View {
    var body: some View {
        TripEditor()
            .padding(.top, 6)
            .padding(.bottom, 2)
            .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.bottom, 12)
    }
}
