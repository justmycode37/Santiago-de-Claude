import SwiftUI
import WidgetKit

/// A saved place in a widget; Home and Work are offered before they are set, too: a tap then opens the search for them.
nonisolated struct PlaceShown: Hashable, Sendable, Identifiable {
    var title: String
    var detail: String
    var symbol: String
    var link: OutsideLink
    var isSet = true
    /// A starred place's name says something about you; "Home" and "Work" do not.
    var isPrivate = false
    var id: OutsideLink { link }

    init(_ p: OutsidePlace, isSet: Bool = true) { (title, detail, symbol, link, self.isSet, isPrivate) = (p.title, p.detail, p.symbol, p.link, isSet, isSet && p.role == .star) }

    /// The chosen ones, else the first of all: Home, Work, the starred ones. A chosen one that is no longer saved says so.
    static func list(_ state: OutsideState, chosen: [String], limit: Int) -> [PlaceShown] {
        let ids = chosen.isEmpty ? [OutsidePlace.home, OutsidePlace.work] + state.places.filter { $0.role == .star }.map(\.id) : chosen
        return ids.prefix(limit).map { id in state.places.first { $0.id == id }.map { PlaceShown($0) } ?? PlaceShown(state.missing(id), isSet: false) }
    }
}

nonisolated extension OutsideState {
    /// What stands for a place that is not there: Home and Work can be set, any other was taken off the saved places.
    func missing(_ id: String) -> OutsidePlace {
        switch id {
        case OutsidePlace.home: OutsidePlace(id: id, role: .home, title: words.home, detail: words.set, symbol: AppSymbol.house)
        case OutsidePlace.work: OutsidePlace(id: id, role: .work, title: words.work, detail: words.set, symbol: "briefcase")
        default: OutsidePlace(id: id, role: .star, title: words.gone, detail: "", symbol: "mappin.slash")
        }
    }
}

/// The place's sign in a grey circle, as in the app's row of saved places; outlined while it is not set.
private struct PlaceSign: View {
    let place: PlaceShown
    let size: CGFloat
    var body: some View {
        Image(symbol: place.symbol)
            .font(.system(size: size * 0.4))
            .foregroundStyle(place.isSet ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(width: size, height: size)
            .background(.primary.opacity(0.08), in: Circle())
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

/// One place: its sign, the way there, its name.
struct PlaceSmall: View {
    let place: PlaceShown
    let words: OutsideWords

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                PlaceSign(place: place, size: 46)
                Spacer()
                Image(systemName: "arrow.triangle.turn.up.right.diamond").flipsForRightToLeftLayoutDirection(true).font(.title3).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            Text(verbatim: place.title).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7).privacySensitive(place.isPrivate)
            if !place.detail.isEmpty { Text(verbatim: place.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).privacySensitive(place.isSet) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(verbatim: words.plans))
    }
}

/// Up to four beside each other, each its own link.
struct PlacesMedium: View {
    let places: [PlaceShown]
    let words: OutsideWords

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(places) { p in
                Link(destination: p.link.url) {
                    VStack(spacing: 6) {
                        PlaceSign(place: p, size: 58)
                        VStack(spacing: 0) {
                            Text(verbatim: p.title).font(.caption.weight(.semibold)).lineLimit(p.detail.isEmpty ? 2 : 1).minimumScaleFactor(0.8).privacySensitive(p.isPrivate)
                            if !p.detail.isEmpty { Text(verbatim: p.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).privacySensitive(p.isSet) }
                        }
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(verbatim: words.plans))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
