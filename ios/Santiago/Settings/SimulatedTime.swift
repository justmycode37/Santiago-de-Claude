import SwiftUI

/// The chip at the foot of the map while the app runs at another time (Settings › Test: another time, `.clock-chip`): says it, and a tap ends it.
struct SimulatedTime: View {
    @State private var on = AppClock.shared.isSimulated

    var body: some View {
        Group {
            if on, !isPicture {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    let text = Self.text(AppClock.now)
                    Button { AppClock.shared.stop() } label: {
                        HStack(spacing: 5) {
                            Icon(WebIcon.Search.clock, size: 15, line: 2.4)
                            Text(verbatim: text).type(13, 600, line: 16.9).monospacedDigit()
                            Icon(WebIcon.K.close, size: 12, line: 3).foregroundStyle(Palette.barSecondary).frame(width: 20, height: 20).background(Palette.pressed, in: Circle())
                        }
                    }
                    .buttonStyle(Chip())
                    .accessibilityLabel("Simulated time: \(text). Tap to go back to the real time")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in on = AppClock.shared.isSimulated }
    }

    private struct Chip: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }
        private struct Look: ButtonStyle {
            func makeBody(configuration: Configuration) -> some View {
                configuration.label.foregroundStyle(Palette.barText).padding(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 6)).frame(minHeight: 30)
                    .surface(configuration.isPressed ? Palette.pressed : Palette.barBg, in: RoundedRectangle(cornerRadius: 15, style: .circular))
                    .contentShape(Rectangle().inset(by: -7))
            }
        }
    }

    /// A picture of a screen on another day (App/DebugScene.swift) shows the screen, not the chip.
    private var isPicture: Bool {
        #if DEBUG
        DebugScene.requested.map { $0.name != "test-clock" } ?? false
        #else
        false
        #endif
    }

    /// "Mon 23 Nov 08:05", Swiss time.
    static func text(_ date: Date) -> String { format.string(from: date) }

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = SwissTime.zone
        f.dateFormat = "EEE d MMM HH:mm"
        return f
    }()
}
