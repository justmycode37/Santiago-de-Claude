import Foundation

/// The offers in the words of the app's language (apps/web/src/extensions/fares/index.ts `compareTickets`, `recommendFares`).
extension FareOffer {
    var title: String {
        let ga = senior == true ? String(localized: "GA Travelcard for Seniors") : String(localized: "GA Travelcard")
        switch kind {
        case .buyHalfFare: return String(localized: "Half Fare Travelcard + tickets")
        case .oneMonthGA: return String(localized: "1-month GA Travelcard")
        case .annualGA: return String(localized: "\(ga), annual payment")
        case .monthlyGA: return String(localized: "\(ga), monthly payment")
        case .tickets: break
        }
        switch counts?.count == 1 ? counts?.first?.offer : nil {
        case .route: return String(localized: "Point-to-point tickets")
        case .halfFareDay: return String(localized: "Half Fare Day Pass")
        case .saverDay: return String(localized: "Saver Day Pass")
        case .friends: return String(localized: "Friends Day Pass for Youth")
        case nil: return String(localized: "A mix of tickets and day passes")
        }
    }

    var detail: String {
        switch kind {
        case .tickets, .buyHalfFare:
            let counts = counts!
            return [counts.map { "\($0.count) × \($0.offer.words)" }.joined(separator: ", ") + ".",
                    card.map { String(localized: "Includes CHF \($0) for the annual Half Fare Travelcard.") },
                    counts.contains { $0.offer == .saverDay } ?
                        String(localized: "Saver Day Pass prices assume the quoted fare is available each time.") : nil,
                    estimated == true ?
                        String(localized: "Missing discounted fares are estimated at 50% of the full fare.") : nil]
                .compactMap(\.self).joined(separator: " ")
        case .oneMonthGA:
            let price = price!
            return String(localized: "CHF \(price) per month of travel, purchased separately for each month.")
        case .annualGA:
            let months = months!
            return months == 1 ?
                String(localized: "Full year paid upfront, including the one month of travel compared here.")
                : String(localized: "Full year paid upfront, including the \(months) months of travel compared here.")
        case .monthlyGA:
            let price = price!, months = months!
            return String(
                localized: "CHF \(price) per month for \(months) months. Six-month minimum term. Check SBB’s cancellation deadline."
            )
        }
    }
}

extension FareOffer.Ticket {
    fileprivate var words: String {
        switch self {
        case .route: String(localized: "route tickets")
        case .halfFareDay: String(localized: "Half Fare Day Pass")
        case .saverDay: String(localized: "Saver Day Pass")
        case .friends: String(localized: "Friends Day Pass for Youth (CHF 80 per group, shared equally)")
        }
    }
}

extension Double {
    /// "CHF 1’234.50", as Swiss price tags have it.
    var chf: String { formatted(.currency(code: "CHF").locale(Locale(identifier: "en_CH"))) }
}
