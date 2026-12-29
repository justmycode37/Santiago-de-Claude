import Foundation

// (a file of its own: the share extension has `Distance` too, but not `AppText`)
nonisolated extension Distance {
    /// The same as it is shown, in the language of the app: "120 מ׳". (The others are parts of texts that are kept and compared.)
    static func shown(_ m: Double) -> String {
        shown(kept: place(m)) ?? place(m)
    }

    /// A distance that was written into a text, "120 m" or "1.2 km", as it is shown; nil in the app's own four languages, which write it so.
    static func shown(kept s: String) -> String? {
        let parts = s.split(separator: " ")
        guard !AppText.language.isOwn, parts.count == 2, let value = Double(parts[0]), value.isFinite,
              parts[1] == "m" || parts[1] == "km" else { return nil }
        let digits = parts[0].split(separator: ".").dropFirst().first?.count ?? 0
        return Measurement(value: value, unit: parts[1] == "m" ? UnitLength.meters : .kilometers).formatted(
            .measurement(
                width: .abbreviated,
                usage: .asProvided,
                numberFormatStyle: .number.precision(.fractionLength(digits)).locale(AppText.locale)
            ).locale(AppText.locale)
        )
    }
}
