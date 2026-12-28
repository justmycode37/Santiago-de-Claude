import SwiftUI

/// What to do first, on a journey's head: "Leave in 5 min +3 min", red only where it is late or cannot be made, and "Platform 7". Beside "Remind me" the platform
/// stands under it, so that how soon it is stays on one line; without that button it stands at the other end. As the letters grow the button goes under both.
struct FirstActionRow<Bell: View>: View {
    let action: FirstAction
    /// Whether `bell` shows anything.
    let hasBell: Bool
    @ViewBuilder let bell: Bell
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if action.text.isEmpty, action.platform?.label.isEmpty != false { bell }
        else if size.isAccessibilitySize { whole }
        else {
            ViewThatFits(in: .horizontal) {
                if hasBell {
                    beside { HStack(alignment: .firstTextBaseline, spacing: 8) { text(); delay }; sign }
                    beside { text(); under }
                    beside { text(.callout); under }
                    if action.late != 0 { beside { text(.callout); delay; sign } }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { text(); delay; Spacer(minLength: 4); sign }
                        .accessibilityElement(children: .combine)
                    VStack(alignment: .leading, spacing: 2) { text(); under }.accessibilityElement(children: .combine)
                }
                whole
            }
        }
    }

    private func beside(@ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2, content: words).accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            bell
        }
    }
    private var whole: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) { text().fixedSize(horizontal: false, vertical: true); delay; sign }
                .accessibilityElement(children: .combine)
            bell
        }
    }

    @ViewBuilder private func text(_ font: Font = .body) -> some View {
        if !action.text.isEmpty {
            Text("\(action.text)\(action.stop.map { " \($0)" } ?? "")")
                .font(font.weight(.semibold))
                .foregroundStyle(action.state == .cancelled || action
                    .state == .lost ? AnyShapeStyle(Palette.alert) : action
                    .state == .gone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
    }
    private var delay: some View { DelayText(minutes: action.late) }
    @ViewBuilder private var sign: some View { if let p = action.platform { PlatformSign(platform: p, full: true) } }
    private var under: some View { HStack(alignment: .firstTextBaseline, spacing: 8) { delay; sign } }
}
