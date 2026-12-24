import SwiftUI

/// The head of the journeys and of a journey (`.sheet-title` in `.sheet-head`): what it is about, round buttons at its end, the last of
/// them the ✕, and what belongs below. It goes into `sheetHead`.
struct JourneyHeader<Title: View, Below: View>: View {
    var back: (label: LocalizedStringKey, action: () -> Void)?
    let onClose: () -> Void
    @ViewBuilder let title: Title
    @ViewBuilder let below: Below

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let back { button(WebIcon.K.back, back.label, back.action) }
                title.frame(maxWidth: .infinity, alignment: .leading)
                button(WebIcon.K.close, "Close journey", onClose)
            }
            .frame(minHeight: 40)
            below
        }
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private func button(_ icon: WebIcon, _ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        RoundButton(icon, size: 32, line: 2, ground: Palette.card, label: label, action: action)
    }
}

extension View {
    /// The name in a journey's head: 22 of the list, 19 of a journey's destination, 18 while there is none.
    func sheetTitle(_ size: CGFloat) -> some View {
        type(size, 700, line: size * 4 / 3, tracking: size == 18 ? 0 : -0.5).lineLimit(1).accessibilityAddTraits(.isHeader)
    }
}

/// Instead of the journeys while there are none (`buildHead` without a journey): what is so, and what can be done about it.
struct JourneyMessage: View {
    let text: String
    var button: (title: LocalizedStringKey, icon: WebIcon?, action: () -> Void)?

    var body: some View {
        WrapLayout(spacing: 12, lineSpacing: 2, isSpread: true, endsLast: true) {
            Text(verbatim: text).sheetType(16).foregroundStyle(Palette.ink3).fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(action: button.action) { HStack(spacing: 8) { if let icon = button.icon { Icon(icon, size: 16) }; Text(button.title) } }
                    .buttonStyle(.pill(.small, ground: Palette.card))
            }
        }
        .padding(.top, 6)
    }
}
