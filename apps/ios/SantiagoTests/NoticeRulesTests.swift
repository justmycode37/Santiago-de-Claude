import Testing
@testable import Santiago

// LOGIC_TEST
struct NoticeRulesTests {
    @Test func undoStaysLongerForWhoNeedsLonger() {
        #expect(NoticeRules.seconds(hasUndo: false, isAssisted: false) == 3)
        #expect(NoticeRules.seconds(hasUndo: false, isAssisted: true) == 3)
        #expect(NoticeRules.seconds(hasUndo: true, isAssisted: false) == 6)
        #expect(NoticeRules.seconds(hasUndo: true, isAssisted: true) == 30)
    }

    @Test func onlyWhatStaysLongCanBePutAway() {
        #expect(NoticeRules.canClose(hasUndo: true, isAssisted: true))
        #expect(!NoticeRules.canClose(hasUndo: true, isAssisted: false))
        #expect(!NoticeRules.canClose(hasUndo: false, isAssisted: true))
    }

    @Test func undoIsSaid() {
        #expect(NoticeRules.spoken("“Gym” removed", hasUndo: true, isAssisted: true) == "“Gym” removed. Undo available")
        #expect(NoticeRules.spoken("Trip removed.", hasUndo: true, isAssisted: true) == "Trip removed. Undo available")
        #expect(NoticeRules
            .spoken("Entfernt: «Gym»", hasUndo: true, isAssisted: true) == "Entfernt: «Gym». Undo available")
        #expect(NoticeRules.spoken("“Gym” removed", hasUndo: true, isAssisted: false) == "“Gym” removed")
        #expect(NoticeRules.spoken("Home saved", hasUndo: false, isAssisted: true) == "Home saved")
    }
}
