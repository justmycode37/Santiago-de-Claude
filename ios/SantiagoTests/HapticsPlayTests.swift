import Testing
import UIKit
@testable import Santiago

/// `Haptics.play` asks the rules of `HapticTests`.
@MainActor struct HapticsPlayTests {
    @Test func onlyGetOffIsPlayedOverSomethingElse() {
        for h in Haptic.all {
            #expect(Haptics.play(h, state: .active) == h.plays(isOn: Haptics.isOn), "\(h)")
            #expect(Haptics.play(h, state: .inactive) == (h == .getOff), "\(h)")
            #expect(!Haptics.play(h, state: .background), "\(h)")
        }
    }

    /// What a list remembers of a drag counts only with a finger there, or just gone: with VoiceOver, a switch or a keyboard its buttons always answer.
    @Test func aDragBlocksNothingWithoutAFinger() {
        let list = ListDrag(), row = ListDrag(), glass = TouchWatch(), finger: Set = [UITouch()]
        row.outer = list
        list.isMoved = true
        #expect(TouchWatch.isHere || !row.isDragged && !list.isDragged)
        glass.touchesBegan(finger, with: UIEvent())
        #expect(list.isDragged && row.isDragged) // (what is in a row lies in the list too)
        (list.isMoved, row.isMoved) = (false, true)
        #expect(!list.isDragged && row.isDragged)
        glass.touchesEnded(finger, with: UIEvent())
        #expect(row.isDragged) // (iOS has the button act a moment before the list hears of it)
        row.isMoved = false
        #expect(!row.isDragged)
    }
}
