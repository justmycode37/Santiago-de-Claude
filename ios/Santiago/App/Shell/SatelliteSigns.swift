import SwiftUI

/// "Loading satellite imagery…" over the bar (`.satellite-status`), four squares of the map coming and going beside it.
struct SatelliteStatus: View {
    var body: some View {
        HStack(spacing: 8) {
            Tiles().accessibilityHidden(true)
            Text("Loading satellite imagery…").type(13, 600)
        }
        .foregroundStyle(Palette.barBg)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .surface(Palette.barText, in: RoundedRectangle(cornerRadius: 20, style: .circular))
        .allowsHitTesting(false)
        .onAppear { AccessibilityNotification.Announcement(String(localized: "Loading satellite imagery…")).post() }
    }

    private struct Tiles: View {
        @Environment(\.accessibilityReduceMotion) private var still
        /// Seconds of each: how far it is ahead of the first.
        private static let ahead = [[0, 0.9], [0.75, 0.45]], takes = 1.2

        var body: some View {
            TimelineView(.animation(paused: still)) { t in
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    ForEach(Self.ahead, id: \.self) { row in
                        GridRow { ForEach(row, id: \.self) { s in tile(((t.date.timeIntervalSinceReferenceDate + s) / Self.takes).truncatingRemainder(dividingBy: 1)) } }
                    }
                }
            }
        }

        private func tile(_ at: Double) -> some View {
            let up = at < 0.45 ? at / 0.45 : at < 0.6 ? 1 : (1 - at) / 0.4
            return RoundedRectangle(cornerRadius: 1.5, style: .circular).frame(width: 6, height: 6).opacity(still ? 1 : 0.32 + 0.68 * UnitCurve.easeInOut.value(at: up))
        }
    }
}

/// A light goes over the map while the satellite's pictures are on their way (`satellite-sweep`).
struct SatelliteSweep: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var isAcross = false

    var body: some View {
        if !still {
            GeometryReader { g in
                LinearGradient(stops: [.init(color: .clear, location: 0.23), .init(color: Palette.sweep, location: 0.48), .init(color: Palette.sweepLight, location: 0.54), .init(color: .clear, location: 0.77)],
                               startPoint: UnitPoint(x: 0, y: 0.35), endPoint: UnitPoint(x: 1, y: 0.65))
                    .offset(x: isAcross ? g.size.width : -g.size.width)
                    .animation(.easeInOut(duration: 1.85).repeatForever(autoreverses: false), value: isAcross)
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { isAcross = true }
        }
    }
}
