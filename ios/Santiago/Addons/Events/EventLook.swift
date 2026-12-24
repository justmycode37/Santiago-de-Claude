import SwiftUI

extension EventKind {
    /// Its sign and its colour (src/extensions/events/index.ts CATEGORIES).
    var icon: WebIcon {
        switch self {
        case .language: WebIcon.Event.language
        case .food: WebIcon.Event.food
        case .legal: WebIcon.Event.legal
        case .jobs: WebIcon.Event.jobs
        case .workshop: WebIcon.Event.workshop
        case .community: WebIcon.Event.community
        case .sport: WebIcon.Event.sport
        case .kids: WebIcon.Event.kids
        case .health: WebIcon.Event.health
        }
    }
}
