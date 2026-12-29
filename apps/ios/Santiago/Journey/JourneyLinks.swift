import SwiftUI

extension View {
    /// Tells the journeys when the app comes back and goes away, and ends the trip once its page is left. (Links to shared ones: `AppRouter`.)
    func journeyLinks() -> some View {
        modifier(JourneyLinks())
    }
}

private struct JourneyLinks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .onChange(of: scene) { _, phase in
                if phase == .active { Task { await store.returned() } }
                else if phase == .background { store.keepCopy() }
            }
            .onChange(of: app.paths) { old, now in if old.isLeft(in: now, \.isTrip) { left() } }
    }

    /// Back from the timetable, or something else took its place: the trip is over, as with the ✕ over the map, unless it is being followed or
    /// has only just been given its start, or waits for a tap on the map. (Once the page is gone, so that it does not empty on its way out.)
    private func left() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if !app.paths.everywhere.contains(where: \.isTrip), !app.asksWhereTo, !app.tripWaits { store.close() }
        }
    }
}

/// It stands on the sheet, which is glass itself: filled, not glass. A tap puts it away.
struct JourneyNoticeBar: View {
    let text: String
    /// As wide as there is room, beside another one that is.
    var isWide = false
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button(action: onTap) {
            Text(verbatim: text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .wholeText()
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, isWide || size.isAccessibilitySize ? 16 : 18)
                .padding(.vertical, 13)
                .frame(maxWidth: isWide || size.isAccessibilitySize ? .infinity : nil, alignment: .leading)
                .background(Palette.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressFade())
        .accessibilityHint("Puts the message away")
    }
}

#Preview { JourneyNoticeBar(text: SavedJourneyLog.Message.saved) {}.padding() }
