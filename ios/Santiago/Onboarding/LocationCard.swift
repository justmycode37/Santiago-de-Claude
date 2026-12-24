import SwiftUI

/// The one thing the app asks on its very first start, over the map: a short card that says what the position is for, and
/// on "Continue" the system's own question, which is where to say no. It goes as soon as that is answered. (The web asks at once.)
struct LocationCard: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if app.askingLocation {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    IconTile(icon: WebIcon.Bar.locate.on(Palette.navy))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start from where you are").type(17, 600, line: 21.25).foregroundStyle(Palette.barText).accessibilityAddTraits(.isHeader)
                        Text("Your location shows the stops around you and starts journeys there. You can also type a start yourself.")
                            .type(14, line: 19.6).foregroundStyle(Palette.barSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                TourButton("Continue") { location.start() }
                LanguageOfferLine { app.openSettings(at: .language) } // (the tour has it too, but is found only in Settings)
            }
            .padding(16)
            .surface(in: RoundedRectangle(cornerRadius: 18, style: .circular))
            .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .onChange(of: location.authorization) { _, now in
                if now != .notDetermined { withAnimation(WebCurve.spring.animation(0.32)) { app.answeredLocation() } }
            }
        }
    }
}
