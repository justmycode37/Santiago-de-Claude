import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
/// A delay with its sign, where the language is written from right to left and where not.
struct SignedNumberTests {
    /// The minutes as the system writes them in that language.
    private func minutes(_ n: Int, _ code: String) -> String {
        Duration.seconds(n * 60)
            .formatted(.units(allowed: [.minutes], width: .abbreviated).locale(Locale(identifier: code)))
    }
    private func shown(_ n: Int, _ code: String) throws -> String {
        let language = try #require(AppLanguage.of(code))
        return SignedNumber.text(n, amount: minutes(abs(n), code), isRightToLeft: language.isRightToLeft)
            .replacing("\u{2066}", with: "[").replacing("\u{2069}", with: "]")
    }

    @Test(arguments: ["ar", "he"])
    func theSignStaysWithItsNumber(_ code: String) throws {
        // (the digits are the language's own)
        for (n, sign) in [(3, "+"), (-2, "−")] {
            let amount = minutes(abs(n), code), digits = String(amount.prefix(while: \.isNumber))
            #expect(!digits.isEmpty)
            #expect(try shown(n, code) == "[\(sign)\(digits)]\(amount.dropFirst(digits.count))")
        }
    }

    @Test func fromLeftToRightNothingIsAdded() throws {
        #expect(try shown(3, "en") == "+\(minutes(3, "en"))" && shown(-2, "de") == "−\(minutes(2, "de"))")
        #expect(SwissTime.delay(3, isRightToLeft: false) == "+\(SwissTime.minutes(3))" && SwissTime.delay(
            -2,
            isRightToLeft: false
        ) == "−\(SwissTime.minutes(2))")
        #expect(SwissTime.shortDelay(3, isRightToLeft: false) == "+3" && SwissTime.shortDelay(
            3,
            mark: "′",
            isRightToLeft: false
        ) == "+3′")
    }

    @Test func withoutAUnitAndWithoutADigit() {
        #expect(SwissTime.shortDelay(3, isRightToLeft: true) == "\u{2066}+3\u{2069}")
        #expect(SwissTime.shortDelay(3, mark: "′", isRightToLeft: true) == "\u{2066}+3′\u{2069}")
        #expect(SignedNumber.text(1, amount: "דקה", isRightToLeft: true) == "+דקה")
    }

    /// A floor below the street; the others have no sign, or theirs.
    @Test func aFloorKeepsItsSign() {
        func shown(_ s: String) -> String {
            s.replacing("\u{2066}", with: "[").replacing("\u{2069}", with: "]")
        }
        #expect([-1, 0, 2].map { shown(QuayText.level($0, isRightToLeft: true)) } == ["[−1]", "0", "2"])
        #expect([-1, 0, 1.5].map { shown([Station3D.Level].signed($0, isRightToLeft: true)) } == ["[−1]", "0", "1.5"])
        #expect(QuayText.level(-1, isRightToLeft: false) == "−1")
        #expect([Station3D.Level].signed(1.5, isRightToLeft: false) == "1.5")
        #expect(SignedNumber.kept("Deck −1", isRightToLeft: true) == "Deck −1")
    }

    @Test func voiceOverGetsNoMarks() {
        #expect(SignedNumber.spoken("a · " + SignedNumber.text(-2, amount: "2 د", isRightToLeft: true)) == "a · −2 د")
    }
}
