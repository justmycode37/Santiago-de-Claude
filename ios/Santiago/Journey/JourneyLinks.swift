import SwiftUI

extension View {
    /// Opens links to shared journeys, and tells the journeys when the app comes back and goes away.
    func journeyLinks() -> some View { modifier(JourneyLinks()) }
    /// Shows what the journeys say for a moment, `foot` points over the bottom of the page or the sheet, whichever is on top.
    func journeyNotices(isOn: Bool = true, foot: CGFloat = 12) -> some View { modifier(JourneyNotices(isOn: isOn, foot: foot)) }
}

private struct JourneyLinks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .onOpenURL { open($0) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let url = $0.webpageURL { open(url) } }
            .onChange(of: scene) { _, phase in
                if phase == .active { Task { await store.returned() } } else if phase == .background { store.keepCopy() }
            }
    }

    private func open(_ url: URL) {
        guard SharedJourney.isLink(url) else { return }
        (app.showSettings, app.showAR) = (false, false)
        (app.tripSheet, app.searching) = (nil, false)
        app.menu.close()
        if app.detent == .peek { app.detent = .half }
        Task { await store.open(link: url) }
    }
}

private struct JourneyNotices: ViewModifier {
    let isOn: Bool
    let foot: CGFloat
    @Environment(JourneyStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let notice = isOn ? store.notice : nil
        content
            .overlay(alignment: .bottom) {
                if let notice {
                    JourneyNoticeBar(text: notice.text) { store.noticeShown() }
                        .padding(.horizontal, 16)
                        .padding(.bottom, foot)
                        .id(notice.id)
                        .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: notice?.id)
            .task(id: notice?.id) {
                guard let notice else { return }
                AccessibilityNotification.Announcement(notice.text).post()
                try? await Task.sleep(for: .seconds(notice.text.count > 45 ? 6 : 4))
                if !Task.isCancelled, store.notice?.id == notice.id { store.noticeShown() }
            }
    }
}

/// It stands on the sheet, which is glass itself: filled, not glass. A tap puts it away.
struct JourneyNoticeBar: View {
    let text: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(verbatim: text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .background(Palette.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressFade())
        .accessibilityHint("Puts the message away")
    }
}

#Preview { JourneyNoticeBar(text: SavedJourneyLog.Message.saved) {}.padding() }
