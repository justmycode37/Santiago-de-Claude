import SwiftUI

extension View {
    /// The list moves as little as it has to for this row to be seen while `isOn`: 8 points clear of the list's upper edge and of the foot, also in a sheet that
    /// is not all the way up (`scrollActiveStep` of src/app/journey-actions.ts).
    func inSight(_ isOn: Bool) -> some View { modifier(InSight(isOn: isOn)) }

    /// Room under the list's last row while `isOn`, so that it too can be brought up there (`inSight`).
    func roomForSight(_ isOn: Bool) -> some View { modifier(RoomForSight(isOn: isOn)) }
}

private struct InSight: ViewModifier {
    let isOn: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.sheetSlots) private var slots

    func body(content: Content) -> some View {
        content.background { if isOn, app.detent != .full { RowSpot(at: .init(sheet: app.sheetHeight, room: slots?.room ?? 0)) } }
    }
}

private struct RoomForSight: ViewModifier {
    let isOn: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View { content.padding(.bottom, isOn && app.detent != .full ? app.screen.size.height : 0) }
}

/// Lies behind the row and knows the list it is in.
private struct RowSpot: UIViewRepresentable {
    /// How high the sheet rests, and what of its lower end is covered: with another of them the row is looked for again.
    struct Place: Equatable { var sheet: CGFloat, room: CGFloat }
    let at: Place

    final class Coordinator { var last: Place? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        guard context.coordinator.last != at else { return }
        context.coordinator.last = at
        // (once the sheet and the rows have their places)
        DispatchQueue.main.async { [weak v, room = at.room] in v?.comeIntoSight(over: room) }
    }
}

private extension UIView {
    func comeIntoSight(over room: CGFloat) {
        guard let window, let list = sequence(first: self, next: \.superview).lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        list.layoutIfNeeded()
        // (where they rest: the sheet may still be on its way there)
        let all = list.convert(list.bounds, to: nil), row = convert(bounds, to: nil)
        let top = all.minY + list.adjustedContentInset.top, foot = min(all.maxY, window.bounds.maxY - room)
        guard foot - top >= 48 else { return }
        let by = row.minY < top + 8 ? row.minY - top - 8 : row.maxY > foot - 8 ? row.maxY - foot + 8 : 0
        if by != 0 { list.contentOffset.y = max(-list.adjustedContentInset.top, list.contentOffset.y + by) }
    }
}
