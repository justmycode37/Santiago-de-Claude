import SwiftUI

/// What add-ons offer for the planned trip, above its journeys (the web's `journey.optionRows`): "Ski down to Furi", the
/// lines that follow and when one is there. A tap plans the trip that way.
struct TripOffers: View {
    @Environment(TripAddons.self) private var addons: TripAddons?

    var body: some View {
        if let addons, !addons.list.isEmpty {
            TimelineView(.periodic(from: .now, by: 10)) { _ in
                let offers = addons.offers(now: AppClock.now)
                if !offers.isEmpty {
                    VStack(spacing: 8) { ForEach(offers) { TripOfferCard(offer: $0) } }.padding(.vertical, 8)
                }
            }
        }
    }
}

private struct TripOfferCard: View {
    let offer: TripOffer

    var body: some View {
        Button { offer.take() } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: offer.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: offer.title).font(.headline).multilineTextAlignment(.leading)
                    WrapLayout(spacing: 5, lineSpacing: 4) {
                        words(offer.before)
                        if offer.lines.isEmpty { Text("on foot") }
                        ForEach(Array(offer.lines.enumerated()), id: \.offset) { LineBadge($1, compact: true) }
                        words(offer.after)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(offer.title). \(offer.text)"))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func words(_ s: String) -> some View {
        let text = s.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { Text(verbatim: text) }
    }
}
