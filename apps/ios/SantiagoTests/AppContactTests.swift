import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
struct AppContactTests {
    /// Nothing is shown of a contact that is half filled in, or has a mistake in it.
    @Test func onlyAWholeContactIsShown() {
        let whole = AppContact(name: "Example", email: "help@example.org", page: "https://example.org/help")
        #expect(whole.isReachable && whole.mail?.absoluteString == "mailto:help@example.org" && whole.site?
            .host() == "example.org")
        #expect(!AppContact(name: "", email: "help@example.org", page: "").isReachable)
        #expect(!AppContact(name: "Example", email: "", page: "").isReachable && !AppContact(
            name: "Example",
            email: "help at example.org",
            page: ""
        ).isReachable)
        #expect(AppContact(name: "Example", email: "help@example.org", page: "example.org").site == nil)
    }

    /// Empty is allowed here (`dev.sh archive` says so); a mistake in what is filled in is not.
    @Test func oursIsEmptyOrRight() {
        let ours = AppContact.ours
        #expect(ours == AppContact(name: "", email: "", page: "") ||
            (ours.isReachable && (ours.page.isEmpty || ours.site != nil)))
    }
}
