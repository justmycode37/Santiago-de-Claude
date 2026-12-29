import Testing
@testable import Santiago

// LOGIC_TEST
struct NumberUnitTests {
    @Test(arguments: [
        ("Hike of 3 h 15 min", "Hike of 3_h 15_min"),
        ("6 min walk · leave 07:13", "6_min walk · leave 07:13"),
        ("التنزه لمدة 3 س 15 د", "التنزه لمدة 3_س 15_د"),
        // no unit after it
        ("04:15 – 05:27", "04:15 – 05:27"), ("7 → 5", "7 → 5"), ("Museum · until 17:00", "Museum · until 17:00"), (
            "",
            ""
        ),
    ])
    func aNumberStaysWithItsUnit(_ text: String, _ tied: String) {
        #expect(NumberUnit.tied(text) == tied.replacing("_", with: "\u{A0}"))
    }
}
