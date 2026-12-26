import SwiftUI

extension View {
    /// Shows what the search says for a moment ("Home saved", "“Gym” removed · Undo") on a screen the system lays over the app. (Everywhere else:
    /// `Toasts`.)
    func searchNotices() -> some View { modifier(SearchNotices()) }
}

private struct SearchNotices: ViewModifier {
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let notice = search.notice
        content
            .overlay(alignment: .bottom) {
                if let notice {
                    SearchNoticeBar(notice: notice).padding(16).id(notice.id)
                        .transition(still ? .opacity : .offset(y: -8).combined(with: .opacity))
                }
            }
            .animation(WebCurve.spring.animation(0.35), value: notice?.id)
    }
}

struct SearchNoticeBar: View {
    let notice: SearchNotice
    @Environment(SearchStore.self) private var search

    var body: some View {
        Toast(text: Text(verbatim: SearchWords.string(notice.text)), actions: actions)
    }

    private var actions: [Toast.Action] {
        (notice.undo == nil ? [] : [.init(title: notice.button.map { Text(verbatim: $0) } ?? Text("Undo")) { Haptics.play(.select); search.undo() }])
            + (notice.canClose ? [.init(title: Text("Close")) { search.closeNotice() }] : [])
    }
}
