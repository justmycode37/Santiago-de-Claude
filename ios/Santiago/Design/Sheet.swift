import SwiftUI

/// A section's heading in the sheet: "Nearby departures", "Recent", with something to do at its end.
struct SheetHeading<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).type(20, 700, line: 25, tracking: -0.5).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing().type(14, 600)
        }
        .padding(.top, 9)
        .padding(.bottom, 3)
    }
}

extension SheetHeading where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
}

/// The head of a card in the sheet (`.ps-head`: a place, a stop, a list): its name, a grey line, and round buttons at its end, the last of
/// them the close button.
struct SheetHeader<Actions: View>: View {
    let title: Text
    var subtitle: Text?
    var back: SheetBack?
    var onClose: (() -> Void)?
    @ViewBuilder var actions: () -> Actions

    init(_ title: Text, subtitle: Text? = nil, back: SheetBack? = nil, onClose: (() -> Void)? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.back = back
        self.onClose = onClose
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 6) {
            if let back {
                RoundButton(WebIcon.Card.back, label: back.label, action: back.action).padding(.leading, back.inset - 14).padding(.trailing, 14 - back.inset)
            }
            VStack(alignment: .leading, spacing: 0) {
                title.type(18, 700, line: 24).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if let subtitle { subtitle.type(12).foregroundStyle(Palette.ink3).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
            if let onClose { CloseButton(action: onClose) }
        }
        .frame(minHeight: 36)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.bottom, 8)
    }
}

extension SheetHeader where Actions == EmptyView {
    init(_ title: Text, subtitle: Text? = nil, back: SheetBack? = nil, onClose: (() -> Void)? = nil) {
        self.init(title, subtitle: subtitle, back: back, onClose: onClose) { EmptyView() }
    }
}

/// The round arrow at the start of a sheet's head: back to the list the card is from.
struct SheetBack {
    let label: LocalizedStringKey
    /// How far it stands from the sheet's edge.
    var inset: CGFloat = 14
    let action: () -> Void

    init(_ label: LocalizedStringKey, inset: CGFloat = 14, action: @escaping () -> Void) { (self.label, self.inset, self.action) = (label, inset, action) }
}

/// What a screen says when it has nothing to show, or could not load it, with what to do next.
struct SheetNote<Action: View>: View {
    let title: Text
    var detail: Text?
    let symbol: String
    @ViewBuilder var action: () -> Action

    init(_ title: LocalizedStringKey, detail: Text? = nil, symbol: String, @ViewBuilder action: @escaping () -> Action) {
        self.init(Text(title), detail: detail, symbol: symbol, action: action)
    }
    /// A text that is in the traveller's language already: shown as it is ("50 %", "*" and "_" in it say nothing).
    init(verbatim title: String, detail: Text? = nil, symbol: String, @ViewBuilder action: @escaping () -> Action) {
        self.init(Text(verbatim: title), detail: detail, symbol: symbol, action: action)
    }
    private init(_ title: Text, detail: Text?, symbol: String, @ViewBuilder action: @escaping () -> Action) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(Palette.ink3).accessibilityHidden(true).padding(.bottom, 2)
            title.type(15, 600).foregroundStyle(Palette.ink)
            if let detail { detail.type(14).foregroundStyle(Palette.ink2) }
            action().padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}

extension SheetNote where Action == EmptyView {
    init(_ title: LocalizedStringKey, detail: Text? = nil, symbol: String) { self.init(title, detail: detail, symbol: symbol) { EmptyView() } }
    init(verbatim title: String, detail: Text? = nil, symbol: String) { self.init(verbatim: title, detail: detail, symbol: symbol) { EmptyView() } }
}
