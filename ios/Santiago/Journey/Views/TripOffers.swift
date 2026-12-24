import SwiftUI

/// What add-ons offer for the planned trip, above its journeys (the web's `journey.optionRows`): "Ski down to Furi", the
/// lines that follow and when one is there. A tap plans the trip that way.
struct TripOffers: View {
    @Environment(TripAddons.self) private var addons: TripAddons?

    var body: some View {
        if let addons, !addons.list.isEmpty {
            Ticking(every: 10) { now in ForEach(addons.offers(now: now)) { TripOfferCard(offer: $0) } }
        }
    }
}

private struct TripOfferCard: View {
    let offer: TripOffer

    var body: some View {
        Button { offer.take() } label: {
            JourneyCardRow {
                Icon(offer.sport.icon, size: 20)
            } text: {
                Text(verbatim: offer.title).sheetType(16, 700)
                // (as one line of text with the badges in it: it breaks between any two words)
                WrapLayout(spacing: 0, lineSpacing: 0) {
                    words(offer.before)
                    if offer.lines.isEmpty { words(String(localized: "on foot")) }
                    ForEach(Array(offer.lines.enumerated()), id: \.offset) { n, line in
                        LineBadge(line, size: .small, hasIcon: line.needsIcon).padding(.trailing, n == offer.lines.count - 1 ? 4 : 0)
                    }
                    words(offer.after)
                }
                .sheetType(14)
                .foregroundStyle(Palette.ink2)
            }
        }
        .buttonStyle(JourneyCardStyle())
        .journeyCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(offer.title). \(offer.text)"))
        .accessibilityAddTraits(.isButton)
    }

    private func words(_ text: String) -> some View {
        ForEach(Array(text.split(separator: " ").enumerated()), id: \.offset) { Text(verbatim: String($1)).padding(.trailing, 4) }
    }
}
