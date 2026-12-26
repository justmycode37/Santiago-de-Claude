import Foundation

/// The prices typed for a trip in place of the known ones, each for its own rate (`edited` in `tripForm` of src/extensions/fares/index.ts): the field on
/// show is that of the rate they travel at, and the other one keeps what was typed for it.
nonisolated struct TypedFares: Equatable, Sendable {
    private var full: String?, half: String?

    /// Nothing known is needed any more.
    var isComplete: Bool { full != nil && half != nil }

    /// What the field of a rate says.
    func text(half isHalf: Bool, known: TicketFare) -> String {
        (isHalf ? half : full) ?? (isHalf ? known.halfFare : known.fare).map { String(format: "%.2f", $0) } ?? ""
    }
    /// (A field also tells of what it was given, which nobody typed.)
    mutating func type(_ text: String, half isHalf: Bool, known: TicketFare) {
        guard text != self.text(half: isHalf, known: known) else { return }
        if isHalf { half = text } else { full = text }
    }
    /// The prices to keep: a field that was emptied has none.
    func fare(known: TicketFare) -> TicketFare {
        TicketFare(fare: full.map(TicketFare.amount) ?? known.fare, halfFare: half.map(TicketFare.amount) ?? known.halfFare)
    }
}

nonisolated extension TicketFare {
    /// The price typed, with a point or a comma; nil: none.
    static func amount(_ text: String) -> Double? { Double(text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")).flatMap { $0 >= 0 ? $0 : nil } }
    static func text(_ amount: Double?) -> String { amount.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_CH"))) } ?? "" }
}
