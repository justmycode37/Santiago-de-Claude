import SwiftUI

extension View {
    /// Shows what the search says for a moment ("Home saved", "“Gym” removed · Undo") at the bottom of a screen.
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
                    SearchNoticeBar(notice: notice)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                        .id(notice.id)
                        .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: notice?.id)
            .sensoryFeedback(trigger: notice?.id) { _, id in id == nil ? nil : notice?.kind == .done ? .success : .warning }
    }
}

/// It stands on the sheet, which is glass itself: a filled capsule, not glass.
struct SearchNoticeBar: View {
    let notice: SearchNotice
    @Environment(SearchStore.self) private var search

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.kind == .done ? "checkmark.circle.fill" : "info.circle.fill").accessibilityHidden(true)
            Text(verbatim: SearchWords.string(notice.text)).multilineTextAlignment(.leading)
            if notice.undo != nil {
                Spacer(minLength: 8)
                Button("Undo") { withAnimation { search.undo() } }
                    .fontWeight(.bold)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .padding(.vertical, -12)
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Palette.onAccent)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
