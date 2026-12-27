import SwiftUI

extension View {
    /// Shows what the search says for a moment ("Home saved", "“Gym” removed · Undo") `foot` points over the bottom of a screen of its own.
    /// (page and map sheet: `notices`, with those of the journeys)
    func searchNotices(foot: CGFloat = 12) -> some View { modifier(SearchNotices(foot: foot)) }
}

private struct SearchNotices: ViewModifier {
    let foot: CGFloat
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let notice = search.notice
        content
            .overlay(alignment: .bottom) {
                if let notice {
                    SearchNoticeBar(notice: notice)
                        .padding(.horizontal, 16).padding(.bottom, foot)
                        .id(notice.id)
                        .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: notice?.id)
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
                Button { Haptics.play(.select); withAnimation { search.undo() } } label: { notice.button.map { Text(verbatim: $0) } ?? Text("Undo") }
                    .fontWeight(.bold)
                    .buttonStyle(.feltPlain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .padding(.vertical, -12)
            }
            if notice.canClose {
                Button { withAnimation { search.closeNotice() } } label: {
                    Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.feltPlain)
                .padding(.vertical, -12).padding(.trailing, -12)
                .accessibilityLabel("Close")
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Palette.onAccent)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
