import SwiftUI

/// The head of the journeys and of a journey: a large name at the leading edge, the round ✕ at its end, and the round arrow before
/// it where there is something to go back to. It goes into `sheetHead`.
struct JourneyHeader: View {
    let title: Text
    var onBack: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let onBack { RoundButton("arrow.backward", label: "Back", action: onBack) }
            title.font(.title2.bold())
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            CloseButton(label: "Close journey", action: onClose)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}
