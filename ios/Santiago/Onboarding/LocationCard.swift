import SwiftUI

/// The one thing the app asks on its very first start, over the map: a short card that says what the position is for, and
/// on "Continue" the system's own question, which is where to say no. It goes as soon as that is answered.
struct LocationCard: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location

    var body: some View {
        if app.askingLocation {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "location.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Palette.navy.gradient, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Start from where you are").font(.headline)
                        Text("Your location shows the stops around you and starts journeys there. You can also type a start yourself.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Button { location.start() } label: { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding(18)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
            .padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .onChange(of: location.authorization) { _, now in
                if now != .notDetermined { withAnimation(.snappy) { app.answeredLocation() } }
            }
        }
    }

}
