import Foundation
import Testing
import UIKit
@testable import Santiago

/// At a memory warning what nobody looks at goes, and comes back when it is needed.
@MainActor @Suite(.serialized) struct GivesBackTests {
    private func warn() {
        let center = NotificationCenter(), ear = GivesBack.listen(center)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        center.removeObserver(ear)
    }

    @Test func anIconIsDrawnAgain() {
        var drawn = 0
        let icon = MapIcon(key: "gives-back-\(UUID())", size: CGSize(width: 8, height: 8)) { _, _, _ in drawn += 1 }
        let theme = MapTheme(dark: false, satellite: false, textScale: 1)
        let before = icon.image(theme)
        _ = icon.image(theme)
        #expect(drawn == 1)
        warn()
        let after = icon.image(theme)
        #expect(drawn == 2 && after.size == before.size && after.scale == before.scale)
    }

    /// The camera's models go at once when it is closed, and never while it is open.
    @Test func theModelsGoOnlyWhenTheCameraIsClosed() {
        EyesRest.cancel()
        #expect(!EyesRest.memoryIsShort(), "it is open, or was never opened")
        EyesRest.soon()
        #expect(EyesRest.isWaiting)
        warn()
        #expect(!EyesRest.isWaiting)
        EyesRest.soon()
        EyesRest.cancel()
        #expect(!EyesRest.isWaiting && !EyesRest.memoryIsShort(), "opened again in time it keeps them")
    }
}
