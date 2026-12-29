import SwiftUI

extension View {
    /// Shows what the journeys and the search say for a moment, `foot` points over the bottom of the page or the sheet, whichever is on top.
    /// One above the other: "“Gym” removed · Undo" can stay for long, and must not be covered.
    func notices(isOn: Bool = true, foot: CGFloat = 12) -> some View {
        modifier(Notices(isOn: isOn, foot: foot))
    }
}

private struct Notices: ViewModifier {
    let isOn: Bool
    let foot: CGFloat
    @Environment(JourneyStore.self) private var journeys
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let ofJourneys = isOn ? journeys.notice : nil
        let ofSearch = isOn ? search.notice : nil
        let coming: AnyTransition = still ? .opacity : .move(edge: .bottom).combined(with: .opacity)
        content
            .overlay(alignment: .bottom) {
                RoomyNotices {
                    VStack(spacing: 8) {
                        if let ofJourneys {
                            JourneyNoticeBar(text: ofJourneys.text, isWide: ofSearch?.undo != nil) {
                                journeys.noticeShown()
                            }
                            .id(ofJourneys.id).transition(coming)
                        }
                        if let ofSearch { SearchNoticeBar(notice: ofSearch).id(ofSearch.id).transition(coming) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, foot)
            }
            .animation(.snappy(duration: 0.3), value: ofJourneys?.id)
            .animation(.snappy(duration: 0.3), value: ofSearch?.id)
            .task(id: ofJourneys?.id) {
                guard let ofJourneys else { return }
                AccessibilityNotification.Announcement(ofJourneys.text).post()
                try? await Task.sleep(for: .seconds(ofJourneys.text.count > 45 ? 6 : 4))
                if !Task.isCancelled, journeys.notice?.id == ofJourneys.id { journeys.noticeShown() }
            }
    }
}

/// What is said, with the letters of the iPhone; only where the very largest have no room on the screen, as two at once on a small iPhone, the next smaller ones that have.
struct RoomyNotices<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if size > .accessibility1 {
            ViewThatFits(in: .vertical) {
                content
                content.dynamicTypeSize(...DynamicTypeSize.accessibility4)
                content.dynamicTypeSize(...DynamicTypeSize.accessibility3)
                content.dynamicTypeSize(...DynamicTypeSize.accessibility2)
                content.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        } else { content }
    }
}
