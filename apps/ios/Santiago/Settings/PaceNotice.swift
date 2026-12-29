import SwiftUI

/// "Walking speed set to Brisk", on the home sheet after the start-up check changed it: stays until it is closed or tapped,
/// which opens Settings at the walking speed (apps/web/src/walk-pace.ts).
struct PaceNotice: View {
    @Environment(AppModel.self) private var app
    @Environment(WalkPace.self) private var pace

    var body: some View {
        if let n = pace.data.notice {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    withAnimation { pace.closeNotice() }
                    app.openSettings(at: .speed)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        SettingIcon(symbol: "figure.walk.motion")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Walking speed set to \(Text(LocalizedStringKey(Settings.nearestPreset(n.to).label)))")
                                .font(.headline)
                            Text(
                                "Was \(Text(LocalizedStringKey(Settings.nearestPreset(n.from).label))). Based on how you walk."
                            )
                            .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                CloseButton { withAnimation { pace.closeNotice() } }
            }
            .padding(14)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.top, 8)
        }
    }
}
