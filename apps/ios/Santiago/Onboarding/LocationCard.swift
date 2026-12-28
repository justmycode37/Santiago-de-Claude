import SwiftUI

/// The one thing the app asks on its very first start, over the map: a short card that says what the position is for, and
/// on "Continue" the system's own question, which is where to say no. It goes as soon as that is answered.
struct LocationCard: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if app.askingLocation {
            VStack(alignment: .leading, spacing: 14) {
                // (the largest letters need more than the screen: the words scroll, the button stays)
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words.padding(.bottom, 20) }.scrollBounceBehavior(.basedOnSize)
                        .mask { Color.black.overlay(alignment: .bottom) { LinearGradient(
                            colors: [.clear, .black],
                            startPoint: .top,
                            endPoint: .bottom
                        ).frame(height: 20).blendMode(.destinationOut) }.compositingGroup() }
                }
                Button { location.start() } label: { Text("Continue").font(.headline).frame(
                    maxWidth: .infinity,
                    minHeight: 30
                ) }
                .mainButton()
                LanguageOfferLine {
                    app
                        .openSettings(
                            at: .language
                        )
                } // (the tour has it too, but does not come where something else opened the app)
            }
            .padding(18)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
            .padding(.horizontal, 12)
            .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .onChange(of: location.authorization) { _, now in
                if now != .notDetermined { withAnimation(.snappy) { app.answeredLocation() } }
            }
        }
    }

    private var words: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "location").font(.title2).rowSymbol()
            VStack(alignment: .leading, spacing: 3) {
                Text("Start from where you are").font(.headline).wholeText()
                Text(
                    "Your location shows the stops around you and starts journeys there. You can also type a start yourself."
                )
                .font(.subheadline).foregroundStyle(.secondary).wholeText()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
