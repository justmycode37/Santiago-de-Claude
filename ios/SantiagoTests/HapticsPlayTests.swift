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
}
