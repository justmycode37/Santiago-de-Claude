import Testing
import UIKit
@testable import Santiago

@MainActor struct PageBehindTests {
    @Test func hidesThePageOnceItLiesBehindAndShowsItAtOnce() async throws {
        let view = UIView(), page = PageBehind(wait: .milliseconds(20))
        page.view = view
        page.isBehind = true
        #expect(!view.isHidden) // (it is still going)
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.isHidden)
        page.isBehind = false
        #expect(!view.isHidden)
    }

    /// At the start the pages that are not on show go as well: VoiceOver stays where it is.
    @Test func saysThatItHasGoneOnlyWhenItWasInFront() async throws {
        var said = 0
        let view = UIView(), page = PageBehind(wait: .milliseconds(20)) { said += 1 }
        page.view = view
        page.isBehind = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.isHidden && said == 0)
        page.isBehind = false
        page.isBehind = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.isHidden && said == 1)
    }

    /// The page the app starts with was never told that it came to the front.
    @Test func saysThatTheFirstPageHasGone() async throws {
        var said = 0
        let view = UIView(), page = PageBehind(wait: .milliseconds(20)) { said += 1 }
        page.view = view
        page.isBehind = false
        page.isBehind = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.isHidden && said == 1)
    }

    /// The wait is over, but the main actor was busy until the page came back.
    @Test func staysOnTheScreenWhenItComesBackAsTheWaitEnds() async throws {
        let view = UIView(), page = PageBehind(wait: .milliseconds(100))
        page.view = view
        page.isBehind = true
        try await Task.sleep(for: .milliseconds(30)) // (the wait has begun)
        usleep(300_000)
        page.isBehind = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(!view.isHidden)
    }
}
