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

    /// A finger the list goes along with is no tap, however little it has moved.
    @Test func aFingerThatScrollsIsNoTap() {
        final class List: UIScrollView {
            var isPulled = false
            override var isDragging: Bool { isPulled }
        }
        final class Finger: UITouch {
            let row = UIView()
            override var view: UIView? { row }
            override func location(in view: UIView?) -> CGPoint { .zero }
        }
        let list = List(), finger = Finger(), glass = TouchWatch()
        list.addSubview(finger.row)
        glass.touchesBegan([finger], with: UIEvent())
        glass.touchesMoved([finger], with: UIEvent())
        #expect(!TouchWatch.isSwipe)
        list.isPulled = true
        glass.touchesMoved([finger], with: UIEvent())
        #expect(TouchWatch.isSwipe)
        glass.touchesEnded([finger], with: UIEvent())
        #expect(TouchWatch.isSwipe) // (the button has its turn a moment later)
        list.isPulled = false
        glass.touchesBegan([finger], with: UIEvent())
        #expect(!TouchWatch.isSwipe)
        glass.touchesEnded([finger], with: UIEvent())
    }
}
