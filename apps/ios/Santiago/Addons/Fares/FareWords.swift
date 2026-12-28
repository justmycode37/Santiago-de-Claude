import SwiftUI

/// The offers in the words of the app's language (apps/web/src/extensions/fares/index.ts `compareTickets`, `recommendFares`).
extension FareOffer {
    var title: String { AppText.string(label) }

    var detail: String {
        switch basis {
        case .tickets(let counts, let card, let saver, let estimated):
            return [counts.map { "\($0.count) × \(AppText.string($0.ticket.rawValue))" }.joined(separator: ", ") + ".",
                    card.map { String(localized: "Includes CHF \($0) for the annual Half Fare Travelcard.") },
                    saver ? String(localized: "Saver Day Pass prices assume the quoted fare is available each time.") :
                        nil,
                    estimated ? String(localized: "Missing discounted fares are estimated at 50% of the full fare.") :
                        nil]
                .compactMap(\.self).joined(separator: " ")
        case .month(let price):
            return String(localized: "CHF \(price) per month of travel, purchased separately for each month.")
        case .yearUpfront(let months):
            return months == 1 ?
                String(localized: "Full year paid upfront, including the one month of travel compared here.")
                : String(localized: "Full year paid upfront, including the \(months) months of travel compared here.")
        case .monthly(let price, let months):
            return String(
                localized: "CHF \(price) per month for \(months) months. Six-month minimum term. Check SBB’s cancellation deadline."
            )
        }
    }
}

extension Double {
    /// "CHF 1’234.50", as Swiss price tags have it.
    var chf: String { formatted(.currency(code: "CHF").locale(Locale(identifier: "en_CH"))) }
}
