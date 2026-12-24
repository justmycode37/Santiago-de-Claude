import SwiftUI

extension Sport {
    /// The skier, the bicycle.
    var icon: WebIcon { self == .ski ? WebIcon.Sport.ski : WebIcon.Sport.bike }
}

/// The dot before a run, a trail, a lift or a walk (`.ski-dot`, `.mtb-dot`). The word beside it says the same.
struct SportDot: View {
    let sport: Sport
    /// Of a run or trail; nil: not known, or climbing.
    var grade: Int?
    var kind = SportLeg.Kind.way

    var body: some View {
        Group {
            switch kind {
            case .lift: RoundedRectangle(cornerRadius: 2, style: .circular).fill(Palette.barText)
            case .walk: Circle().strokeBorder(Color(hex: 0x8E8E93), lineWidth: 2)
            case .way:
                let ink = grade == nil ? Color(hex: 0x7A7A80) : Color(sport.ink(grade))
                if sport == .mtb, let grade, grade > 3 { // (hard: a diamond, not only a colour)
                    RoundedRectangle(cornerRadius: 2, style: .circular).fill(ink).scaleEffect(0.85).rotationEffect(.degrees(45))
                } else { Circle().fill(ink) }
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

/// An area's file on its way, or not to be had.
struct SportAreaLoader<Content: View>: View {
    let store: SportStore
    let id: String
    @ViewBuilder var content: (SportArea) -> Content
    @State private var hasFailed = false

    var body: some View {
        if let area = store.loaded[id] {
            content(area)
        } else {
            VStack {
                if hasFailed {
                    SheetNote("Could not load this area", detail: Text(verbatim: store.sport.areaNotLoaded), symbol: "wifi.exclamationmark") {
                        Button("Try again") { hasFailed = false }.buttonStyle(.cardAction)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                }
            }
            .task(id: hasFailed) { if !hasFailed { hasFailed = await store.load(id) == nil } }
        }
    }
}
