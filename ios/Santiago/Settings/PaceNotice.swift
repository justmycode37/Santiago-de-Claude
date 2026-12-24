import SwiftUI

/// "Walking speed set to Brisk", at the top of the screen over everything, Settings too, after the start-up check changed it (src/walk-pace.ts,
/// `.pace-note`): stays until it is closed, or leads to the walking speed in Settings.
struct PaceNotice: View {
    let notice: PaceData.Notice
    @Environment(AppModel.self) private var app
    @Environment(WalkPace.self) private var pace

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(icon: WebIcon.Settings.adjustToHowIWalk)
            VStack(alignment: .leading, spacing: 0) {
                Text("Walking speed set to \(name(notice.to))").type(16, 600, line: 20.8).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
                Text("Was \(name(notice.from)). Based on how you walk.").type(14, line: 19.6)
                Button {
                    pace.closeNotice()
                    app.openSettings(at: .speed)
                } label: { Text("Open Settings").type(14, 600, line: 18.2) }
                    .buttonStyle(Go())
                    .padding(.top, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            NoticeClose(label: "Close this notice") { pace.closeNotice() }
        }
        .foregroundStyle(Palette.barText)
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 12))
        .surface(in: RoundedRectangle(cornerRadius: 20, style: .circular))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .circular).inset(by: -0.25).stroke(Palette.hair, lineWidth: 0.5) }
        .frame(maxWidth: 440)
        .accessibilityElement(children: .contain)
    }

    private func name(_ kmh: Double) -> Text { Text(LocalizedStringKey(Settings.nearestPreset(kmh).label)) }

    private struct Go: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.felt(nil).buttonStyle(Look()) }
        private struct Look: ButtonStyle {
            func makeBody(configuration: Configuration) -> some View {
                configuration.label.foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 36)
                    .background { RoundedRectangle(cornerRadius: 18, style: .circular).fill(Palette.userBlue).overlay { if configuration.isPressed { RoundedRectangle(cornerRadius: 18, style: .circular).fill(.black.opacity(0.18)) } } }
                    .contentShape(Rectangle().inset(by: -4))
            }
        }
    }
}

/// The round × of a notice over the map (`.pace-note-x`).
struct NoticeClose: View {
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(WebIcon.Bar.closePage, size: 12, line: 2.4).foregroundStyle(Palette.barText).frame(width: 32, height: 32)
                .background(Palette.rowBg, in: Circle()).contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(label)
    }
}
