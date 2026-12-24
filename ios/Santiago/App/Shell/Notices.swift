import SwiftUI

/// What the search and the journeys say for a moment (index.html `.toast`): under what stands at the top of the screen, and at its foot while
/// something is typed or the menu is out. One above the other: "“Gym” removed · Undo" can stay for long, and must not be covered. The notice about
/// the walking speed is always at the top, and they are below it.
struct Toasts: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var journeys
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(WalkPace.self) private var pace
    @Environment(\.accessibilityReduceMotion) private var still

    private var isAtFoot: Bool { app.searching || app.menu != .closed }
    /// Trips are kept (as `FareStore.keeping`): switched off in the settings, or with its add-on.
    private var keepsTrips: Bool { addons.isEnabled(.fares) && app.settings.settings.fareTracking }

    var body: some View {
        let ofJourneys = journeys.notice, ofSearch = search.notice, ofPace = pace.data.notice
        VStack(spacing: 10) {
            if let ofPace { PaceNotice(notice: ofPace).padding(.horizontal, -4).transition(still ? .opacity : .offset(y: -16).combined(with: .opacity)) }
            VStack(spacing: 8) {
                if let ofJourneys {
                    Button { journeys.noticeShown() } label: { Toast(text: Text(verbatim: ofJourneys.text)) }
                        .buttonStyle(PressFade()).accessibilityHint("Puts the message away")
                        .id(ofJourneys.id).transition(coming)
                }
                if let ofSearch { SearchNoticeBar(notice: ofSearch).id(ofSearch.id).transition(coming) }
            }
            .frame(maxHeight: .infinity, alignment: isAtFoot ? .bottom : .top)
        }
        .padding(.horizontal, 16)
        .padding(.top, max(app.isCovered(search) ? 0 : app.topBar - app.screen.top, 58) + 10)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(WebCurve.spring.animation(0.55), value: ofPace)
        .animation(WebCurve.spring.animation(0.35), value: ofJourneys?.id)
        .animation(WebCurve.spring.animation(0.35), value: ofSearch?.id)
        .task(id: ofJourneys?.id) {
            guard let ofJourneys else { return }
            AccessibilityNotification.Announcement(ofJourneys.text).post()
            try? await Task.sleep(for: .seconds(ofJourneys.text.count > 45 ? 6 : 4))
            if !Task.isCancelled, journeys.notice?.id == ofJourneys.id { journeys.noticeShown() }
        }
        .onChange(of: keepsTrips) { _, on in if !on { search.closeNotice() } } // (the "Undo" of a removed trip would bring nothing back)
    }

    private var coming: AnyTransition { still ? .opacity : .offset(y: -8).combined(with: .opacity) }
}
