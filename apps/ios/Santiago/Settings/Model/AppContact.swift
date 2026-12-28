import Foundation

/// Who stands behind the app and how to reach them: the one place for it. Settings › About has the mail, Settings › Privacy says who is
/// responsible and that a shared journey is deleted on request. Until name and mail are filled in the app shows none of it, and
/// `scripts/dev.sh archive` says that it is missing.
nonisolated struct AppContact: Equatable, Sendable {
    var name: String
    var email: String
    /// A page for questions, as in App Store Connect ("https://…"). Its host goes on `PrivacyNotice.links` too.
    var page: String

    /// (to be given by the people who publish the app, on this one line: dev.sh reads it)
    static let ours = AppContact(name: "", email: "", page: "")

    /// There is somebody to write to.
    var isReachable: Bool { !name.isEmpty && mail != nil }
    var mail: URL? { email.firstMatch(of: #/^[^@\s]+@[^@\s]+\.[^@\s]+$/#) == nil ? nil : URL(string: "mailto:" + email)
    }
    var site: URL? { page.hasPrefix("https://") ? URL(string: page) : nil }
}
