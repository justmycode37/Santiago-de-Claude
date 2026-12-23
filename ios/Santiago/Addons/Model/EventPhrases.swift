import Foundation

/// What the events' own data says again and again about cost, registration and who may come: these few sentences are in the
/// app's languages. Everything else stays as the organiser wrote it (the event's page can translate it).
nonisolated enum EventPhrases {
    static func text(_ words: String) -> String {
        switch words {
        case "Free", "gratis", "Freier Eintritt": String(localized: "Free")
        case "Free meal": String(localized: "Free meal")
        case "Check fees with the organizer": String(localized: "Check fees with the organizer")
        case "See organizer for fees": String(localized: "See organizer for fees")
        case "Check with the organizer": String(localized: "Check with the organizer")
        case "Contact the organizer for registration details": String(localized: "Contact the organizer for registration details")
        case "See organizer’s event page": String(localized: "See organizer’s event page")
        case "No registration required": String(localized: "No registration required")
        case "No registration needed": String(localized: "No registration needed")
        case "See organizer for participation details": String(localized: "See organizer for participation details")
        case "Drop in": String(localized: "Drop in")
        case "Local residents and visitors": String(localized: "Local residents and visitors")
        case "LGBTQIA+ community; see the event page for age and participation details.": String(localized: "LGBTQIA+ community; see the event page for age and participation details.")
        case "Local German learners": String(localized: "Local German learners")
        case "French learners · see the organizer’s entry requirements": String(localized: "French learners · see the organizer’s entry requirements")
        case "Families raising children in more than one language": String(localized: "Families raising children in more than one language")
        case "Migrant women": String(localized: "Migrant women")
        case "Multilingual families": String(localized: "Multilingual families")
        case "Blind and low-vision participants; check course-specific eligibility": String(localized: "Blind and low-vision participants; check course-specific eligibility")
        case "Open to everyone": String(localized: "Open to everyone")
        case "Anyone who wants to practise German": String(localized: "Anyone who wants to practise German")
        default: words
        }
    }
}
