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
                Image(systemName: offer.symbol).font(.system(size: 18, weight: .medium))
            } text: {
                Text(verbatim: offer.title).sheetType(16, 700)
                WrapLayout(spacing: 4, lineSpacing: 3) {
                    words(offer.before)
                    if offer.lines.isEmpty { Text("on foot") }
                    ForEach(Array(offer.lines.enumerated()), id: \.offset) { LineBadge($1, size: .small, hasIcon: $1.needsIcon) }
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

    @ViewBuilder private func words(_ s: String) -> some View {
        let text = s.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { Text(verbatim: text) }
    }
}
