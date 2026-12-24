import Foundation

// (a file of its own: the share extension has `Distance` too, but not `AppText`)
nonisolated extension Distance {
    /// The same as it is shown, in the language of the app: "120 מ׳". (The others are parts of texts that are kept and compared.)
    static func shown(_ m: Double) -> String {
        guard !AppText.language.isOwn else { return place(m) }
        let (value, unit, digits): (Double, UnitLength, Int) = m < 950 ? (Double(max(10, tens(m))), .meters, 0)
            : m < 9950 ? ((m / 100 + 0.5).rounded(.down) / 10, .kilometers, 1) : ((m / 1000 + 0.5).rounded(.down), .kilometers, 0)
        return Measurement(value: value, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)).locale(AppText.locale)).locale(AppText.locale))
    }
}
