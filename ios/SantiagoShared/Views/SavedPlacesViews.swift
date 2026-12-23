import SwiftUI
import WidgetKit

/// A saved place in a widget; Home and Work are offered before they are set, too: a tap then opens the search for them.
nonisolated struct PlaceShown: Hashable, Sendable, Identifiable {
    var title: String
    var detail: String
    var symbol: String
    var link: OutsideLink
    var isSet = true
    var id: OutsideLink { link }

    init(_ p: OutsidePlace) { (title, detail, symbol, link) = (p.title, p.detail, p.symbol, p.link) }
    private init(unset title: String, symbol: String, link: OutsideLink, words: OutsideWords) { (self.title, detail, self.symbol, self.link, isSet) = (title, words.set, symbol, link, false) }

    /// The chosen ones that are still saved, else the first of all: Home, Work, the starred ones.
    static func list(_ state: OutsideState, chosen: [String], limit: Int) -> [PlaceShown] {
        let mine = chosen.compactMap { id in state.places.first { $0.id == id } }
        if !mine.isEmpty { return mine.prefix(limit).map(PlaceShown.init) }
        func role(_ r: OutsidePlace.Role, _ title: String, _ symbol: String, _ link: OutsideLink) -> PlaceShown {
            state.places.first { $0.role == r }.map(PlaceShown.init) ?? PlaceShown(unset: title, symbol: symbol, link: link, words: state.words)
        }
        let first = [role(.home, state.words.home, AppSymbol.house, .home), role(.work, state.words.work, "briefcase", .work)]
        return Array((first + state.places.filter { $0.role == .star }.map(PlaceShown.init)).prefix(limit))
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
                Image(systemName: "arrow.triangle.turn.up.right.diamond").font(.title3).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            Text(verbatim: place.title).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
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
                            Text(verbatim: p.title).font(.caption.weight(.semibold)).lineLimit(p.detail.isEmpty ? 2 : 1).minimumScaleFactor(0.8)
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
