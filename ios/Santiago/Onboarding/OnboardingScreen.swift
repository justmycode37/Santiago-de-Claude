import SwiftUI

// Placeholder from the scaffold: the onboarding feature replaces this view.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Text("Santiago").font(.largeTitle.bold()).foregroundStyle(Palette.navy)
            Text("Swiss public transport, places and events.").multilineTextAlignment(.center)
            Spacer()
            Button("Start") { app.finishOnboarding() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding()
    }
}
