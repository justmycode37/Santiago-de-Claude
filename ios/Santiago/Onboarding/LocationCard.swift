import SwiftUI

/// The one thing the app asks on its very first start, over the map: a short card that says what the position is for, and
/// only on "Continue" the system's own question. "Not now" leaves it to the map's location button.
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
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(spacing: 10) { buttons }
                }
                .controlSize(.large)
            }
            .padding(18)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
            .padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { close() } label: { Text("Not now").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        Button { close(); location.start() } label: { Text("Continue").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
    }

    private func close() { withAnimation(.snappy) { app.answeredLocation() } }
}
