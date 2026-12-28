import SwiftUI

/// The chip over the map while the app runs at another time (Settings › Testing tools): says it, and a tap ends it.
struct SimulatedTime: View {
    @State private var on = AppClock.shared.isSimulated

    var body: some View {
        Group {
            if on, !isPicture {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    let text = Self.text(AppClock.now)
                    Button { AppClock.shared.stop() } label: {
                        Label { Text(verbatim: text).monospacedDigit() } icon: { Image(systemName: "clock.badge.xmark")
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Simulated time: \(text). Tap to go back to the real time")
                }
                .padding(.top, 4)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in
            withAnimation { on = AppClock.shared.isSimulated }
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
    static func text(_ date: Date) -> String {
        format.string(from: date)
    }

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = SwissTime.zone
        f.dateFormat = "EEE d MMM HH:mm"
        return f
    }()
}
