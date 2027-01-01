#if targetEnvironment(macCatalyst)
    import SwiftUI

    // The tests run the app on a Mac, which has no Live Activities and no translation: there an activity is always refused, and nothing is
    // translated.

    extension View {
        func translationPresentation(isPresented _: Binding<Bool>, text _: String) -> some View {
            self
        }
    }

    nonisolated protocol ActivityAttributes: Codable, Sendable {
        associatedtype ContentState: Codable, Hashable, Sendable
    }

    nonisolated struct ActivityContent<State: Sendable>: Sendable {
        var state: State
        var staleDate: Date?
    }

    nonisolated struct ActivityAuthorizationInfo {
        let areActivitiesEnabled = false
    }

    nonisolated enum ActivityState { case active, ended, dismissed, stale }

    nonisolated enum ActivityUIDismissalPolicy { case immediate, after(Date) }

    nonisolated final class Activity<Attributes: ActivityAttributes>: Sendable {
        struct Refused: Error {}
        static var activities: [Activity] { [] }
        let content: ActivityContent<Attributes.ContentState>
        var activityState: ActivityState { .ended }

        private init(content: ActivityContent<Attributes.ContentState>) {
            self.content = content
        }

        static func request(
            attributes _: Attributes,
            content _: ActivityContent<Attributes.ContentState>
        ) throws -> Activity {
            throw Refused()
        }
        func update(_: ActivityContent<Attributes.ContentState>) async {}
        func end(
            _: ActivityContent<Attributes.ContentState>?,
            dismissalPolicy _: ActivityUIDismissalPolicy
        ) async {}
    }
#endif
