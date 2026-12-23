import SwiftUI

extension AppModel {
    /// A page is looked at, with nothing over it. (All three are always there, with what is open on them: `RootView`.)
    func isLookedAt(_ page: AppPage) -> Bool {
        self.page == page && !searching && !showSettings && !showAR && station3D == nil
    }
}

/// What counts down by itself: drawn again every few seconds, and only while its page is looked at.
struct Ticking<Content: View>: View {
    let seconds: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(AppModel.self) private var app
    @Environment(\.page) private var page

    init(every seconds: Double, @ViewBuilder content: @escaping (Date) -> Content) { (self.seconds, self.content) = (seconds, content) }

    var body: some View {
        TimelineView(.animation(minimumInterval: seconds, paused: !app.isLookedAt(page))) { _ in content(AppClock.now) }
    }
}
