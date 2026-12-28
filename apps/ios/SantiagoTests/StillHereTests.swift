// LOGIC_TEST
import Testing
@testable import Santiago

/// A page that plans from "here", on a phone that lies on the table.
struct StillHereTests {
    /// The phone as iOS has it: while it lies still it says nothing, also asked for the exact position, until it is made to begin again; then a
    /// fix comes after a moment.
    private struct Phone {
        var fix: StillHere.Fix? = .init(accuracy: 6, at: 0)
        var accuracy = 6.0, delay = 4.0, hasReception = true
        /// Seconds the exact position was asked for.
        var asked = 0.0
        var since: Double?

        mutating func second(_ now: Double, _ step: StillHere.Step) {
            let needs: Set<LocationNeed> = step == .rest ? [] : [.way]
            guard LocationPlan.of(tracking: .off, needs: needs, isInFront: true, isSettled: true).filterM == nil
            else { return since = nil }
            asked += 1
            if step == .ask(anew: true) { since = now }
            if hasReception, let since, now - since >= delay { fix = .init(accuracy: accuracy, at: now) }
        }
    }

    /// Lets the page be on show from `from` on; how many of those seconds had no good fix.
    private func look(_ phone: inout Phone, from: Int = 1, seconds: Int = 300, keeps: Bool = true) -> Int {
        var still = StillHere(), missing = 0
        for s in from ..< (from + seconds) {
            let now = Double(s)
            let step = keeps ? still.step(phone.fix, now: now) : .rest
            phone.second(now, step)
            if !(phone.fix.map { StillHere.isGood($0, now: now) } ?? false) { missing += 1 }
        }
        return missing
    }

    @Test func aPhoneThatLiesStillForFiveMinutesIsStillHere() {
        var phone = Phone(), left = Phone()
        #expect(look(&phone) == 0, "the departures from here and the times to leave stay")
        #expect(phone.asked <= 30, "and the exact position is asked for a few seconds a minute only: \(phone.asked)")
        #expect(look(&left, keeps: false) > 150, "without asking the fix runs out after two minutes")
    }

    @Test func anOldFixIsRenewedAtOnce() {
        var phone = Phone()
        #expect(look(&phone, from: 900) <= 5)
    }

    @Test func insideABuildingALessExactFixIsTaken() {
        var phone = Phone(accuracy: 65)
        #expect(look(&phone) == 0)
        #expect(phone.asked <= 60, "\(phone.asked)")
    }

    @Test func withoutReceptionItRestsInBetween() {
        var phone = Phone(fix: nil, hasReception: false)
        #expect(look(&phone) == 300)
        #expect(phone.asked <= 160, "\(phone.asked)")
        phone.hasReception = true
        #expect(look(&phone, from: 301) <= 40, "and finds you when it is back")
    }

    @Test func whileFixesComeNothingIsAsked() {
        var still = StillHere()
        for s in 0 ..< 300 { #expect(still.step(.init(accuracy: 40, at: Double(s - s % 30)), now: Double(s)) == .rest) }
    }

    @Test func iOSIsToldAnewWhenNothingComes() {
        var still = StillHere()
        #expect((0 ..< 20).filter { still.step(nil, now: Double($0)) == .ask(anew: true) } == [0, 15])
    }
    /// Without "Precise Location": at most every five minutes, also where no place comes at all.
    @Test func aRoughPlaceIsAskedForAFewTimesAnHour() {
        var asked: [Double] = [], last = -Double.infinity
        for now in stride(from: 0.0, to: 3600, by: 15)
            where StillHere.isRoughOld(age: nil, asked: now - last) { asked.append(now); last = now }
        #expect(asked.count == 12)
        #expect(!StillHere.isRoughOld(age: 200, asked: .infinity))
        #expect(StillHere.isRoughOld(age: 400, asked: 300))
    }
}
