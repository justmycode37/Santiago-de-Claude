import Foundation

/// What the events' own data says again and again about cost, registration and who may come: these few sentences are in the
/// app's languages. Everything else stays as the organiser wrote it (the event's page can translate it).
nonisolated enum EventPhrases {
    static func text(_ words: String) -> String {
        known(words) ?? words
    }

    /// One of our own sentences in the app's language; nil for the organiser's words.
    static func known(_ words: String) -> String? {
        switch words {
        case "Free", "gratis",
             "Freier Eintritt": String(localized: "Free of charge") // ("Free" alone is also "at liberty")
        case "Free meal": String(localized: "Free meal")
        case "Check fees with the organizer": String(localized: "Check fees with the organizer")
        case "See organizer for fees": String(localized: "See organizer for fees")
        case "Check with the organizer", "Check with organizer": String(localized: "Check with the organizer")
        case "Contact the organizer for registration details": String(
                localized: "Contact the organizer for registration details"
            )
        case "See organizer’s event page": String(localized: "See organizer’s event page")
        case "No registration required": String(localized: "No registration required")
        case "No registration needed": String(localized: "No registration needed")
        case "See organizer for participation details": String(localized: "See organizer for participation details")
        case "Drop in": String(localized: "Drop in")
        case "Local residents and visitors": String(localized: "Local residents and visitors")
        case "LGBTQIA+ community; see the event page for age and participation details.": String(
                localized: "LGBTQIA+ community; see the event page for age and participation details."
            )
        case "Local German learners": String(localized: "Local German learners")
        case "French learners · see the organizer’s entry requirements": String(
                localized: "French learners · see the organizer’s entry requirements"
            )
        case "Families raising children in more than one language": String(
                localized: "Families raising children in more than one language"
            )
        case "Migrant women": String(localized: "Migrant women")
        case "Multilingual families": String(localized: "Multilingual families")
        case "Blind and low-vision participants; check course-specific eligibility": String(
                localized: "Blind and low-vision participants; check course-specific eligibility"
            )
        case "Open to everyone": String(localized: "Open to everyone")
        case "Anyone who wants to practise German": String(localized: "Anyone who wants to practise German")
        case "Ask the organizer about cost": String(localized: "Ask the organizer about cost")
        case "Ask about course and materials fees": String(localized: "Ask about course and materials fees")
        case "Advance registration required": String(localized: "Advance registration required")
        case "Contact the organizer": String(localized: "Contact the organizer")
        case "Register on the organizer’s page": String(localized: "Register on the organizer’s page")
        case "Open group": String(localized: "Open group")
        case "Registration requested": String(localized: "Registration requested")
        case "Registration required": String(localized: "Registration required")
        case "Adults in the city of Zürich who speak little or no German": String(
                localized: "Adults in the city of Zürich who speak little or no German"
            )
        case "Blind and low-vision people": String(localized: "Blind and low-vision people")
        case "Blind and low-vision players": String(localized: "Blind and low-vision players")
        case "Refugees, newcomers and local residents": String(localized: "Refugees, newcomers and local residents")
        case "Migrants, young people and local residents": String(
                localized: "Migrants, young people and local residents"
            )
        case "Women enrolled in French or literacy classes at Camarada": String(
                localized: "Women enrolled in French or literacy classes at Camarada"
            )
        case "Migrants with French at A2 level or above": String(localized: "Migrants with French at A2 level or above")
        case "Women seeking digital support": String(localized: "Women seeking digital support")
        case "Newcomers and German learners": String(localized: "Newcomers and German learners")
        case "German learners": String(localized: "German learners")
        case "German learners at A1–A2": String(localized: "German learners at A1–A2")
        case "Adults learning German": String(localized: "Adults learning German")
        case "Refugees learning German": String(localized: "Refugees learning German")
        case "Migrants and local residents": String(localized: "Migrants and local residents")
        case "Young refugees and German learners": String(localized: "Young refugees and German learners")
        case "Migrant women and Swiss women": String(localized: "Migrant women and Swiss women")
        case "French learners": String(localized: "French learners")
        case "Asylum seekers and neighbours": String(localized: "Asylum seekers and neighbours")
        case "People with physical, sensory or intellectual disabilities": String(
                localized: "People with physical, sensory or intellectual disabilities"
            )
        case "Participants in the intercultural women’s group": String(
                localized: "Participants in the intercultural women’s group"
            )
        case "Deaf and hard-of-hearing participants; access arrangements vary by event": String(
                localized: "Deaf and hard-of-hearing participants; access arrangements vary by event"
            )
        case "Wheelchair athletes": String(localized: "Wheelchair athletes")
        case "People who want help with written German": String(localized: "People who want help with written German")
        case "People living with dementia and those who accompany them": String(
                localized: "People living with dementia and those who accompany them"
            )
        case "Dates by language · see local programme": String(localized: "Dates by language · see local programme")
        case "Session times by arrangement": String(localized: "Session times by arrangement")
        case "Twice weekly · times depend on intake": String(localized: "Twice weekly · times depend on intake")
        case "2 hours weekly · timetable by semester": String(localized: "2 hours weekly · timetable by semester")
        case "School year · morning or afternoon groups": String(localized: "School year · morning or afternoon groups")
        case "Enquire at reception Tuesdays 09:00–11:30": String(localized: "Enquire at reception Tuesdays 09:00–11:30")
        case "CHF 10 enrolment, then CHF 10 or 20 per month depending on permit": String(
                localized: "CHF 10 enrolment, then CHF 10 or 20 per month depending on permit"
            )
        case "School year, Sep–Jun": String(localized: "School year, Sep–Jun")
        case "Migrant women of any residence status": String(localized: "Migrant women of any residence status")
        case "Migrant women, primarily Lausanne residents": String(
                localized: "Migrant women, primarily Lausanne residents"
            )
        case "Migrants seeking advice": String(localized: "Migrants seeking advice")
        case "Migrants learning Italian": String(localized: "Migrants learning Italian")
        case "Migrants building everyday skills": String(localized: "Migrants building everyday skills")
        case "Anyone needing a meal": String(localized: "Anyone needing a meal")
        case "Anyone seeking German practice": String(localized: "Anyone seeking German practice")
        default: filledIn(words)
        }
    }

    /// Our sentences with a name, a number or a price in them.
    private static func filledIn(_ words: String) -> String? {
        if let m = words
            .wholeMatch(
                of: #/(?:(?:Timetable|Session times|times) from|Ask|Confirm session time with) (.+?)(?: for (?:group|class) times)?/#
            )
        {
            return String(localized: "Timetable from \(String(m.1))")
        }
        if let m = words.wholeMatch(of: #/Call ([\d ]+) to ask about dates and registration/#) {
            return String(localized: "Call \(String(m.1)) to ask about dates and registration")
        }
        if let m = words
            .wholeMatch(of: #/Registration: (.+)/#) { return String(localized: "Registration: \(String(m.1))") }
        if let m = words
            .wholeMatch(of: #/Contact (.+) to enrol/#) { return String(localized: "Contact \(String(m.1)) to enrol") }
        if let m = words
            .wholeMatch(of: #/CHF (\d+) registration fee/#)
        {
            return String(localized: "CHF \(String(m.1)) registration fee")
        }
        if let m = words
            .wholeMatch(of: #/CHF (\d+) per visit/#) { return String(localized: "CHF \(String(m.1)) per visit") }
        if let m = words
            .wholeMatch(of: #/CHF (\d+) plus materials/#)
        {
            return String(localized: "CHF \(String(m.1)) plus materials")
        }
        if let m = words
            .wholeMatch(of: #/Appointments via (.+)/#) { return String(localized: "Appointments via \(String(m.1))") }
        if let m = words
            .wholeMatch(of: #/Register via (.+)/#) { return String(localized: "Register via \(String(m.1))") }
        return nil
    }

    // MARK: When

    /// The rhythm of an event that has no one date ("Tuesdays in even-numbered weeks, 11:30–12:30"), where it is in our words;
    /// as written in English, and where the organiser wrote it.
    static func rhythm(_ words: String, locale: Locale) -> String {
        guard locale.language.languageCode != .english else { return words }
        if let whole = known(words) { return whole }
        let parts = words.components(separatedBy: " · ").map { part in days(part, locale: locale) ?? text(part) }
            .joined(separator: " · ")
        return parts.prefix(1).uppercased() + parts.dropFirst()
    }

    /// Whether the rhythm is told in our words, all of it.
    static func isKnownRhythm(_ words: String) -> Bool {
        known(words) != nil || words.components(separatedBy: " · ").allSatisfy { days(
            $0,
            locale: Locale(identifier: "de")
        ) != nil || known($0) != nil }
    }

    /// Weekdays with their times: "Mon, Wed & Thu 09:00–12:00", "Every other Monday 18:00–20:00"; nil for anything else.
    private static func days(_ part: String, locale: Locale) -> String? {
        func day(_ word: Substring) -> String? {
            var c = Calendar(identifier: .gregorian)
            c.locale = Locale(identifier: "en")
            guard let i = c.shortWeekdaySymbols.firstIndex(where: { word.hasPrefix($0) }),
                  [c.shortWeekdaySymbols[i], c.weekdaySymbols[i], c.weekdaySymbols[i] + "s"].contains(String(word))
            else { return nil }
            c.locale = locale
            return c.standaloneWeekdaySymbols[i]
        }
        if let m = part.wholeMatch(of: #/(\w+) in even-numbered weeks, ([\d:–]+)/#), let d = day(m.1) {
            return String(localized: "\(d) in even-numbered weeks, \(String(m.2))")
        }
        if let m = part.wholeMatch(of: #/Every other (\w+) ([\d:–]+)/#),
           let d = day(m.1) { return String(localized: "\(d) every other week, \(String(m.2))") }
        if let m = part.wholeMatch(of: #/First (\w+) monthly ([\d:–]+)/#),
           let d = day(m.1) { return String(localized: "First \(d) of the month, \(String(m.2))") }
        if let m = part.wholeMatch(of: #/Second and fourth (\w+) ([\d:–]+)/#), let d = day(m.1) {
            return String(localized: "Second and fourth \(d) of the month, \(String(m.2))")
        }
        if let m = part
            .wholeMatch(of: #/Weekdays from ([\d:]+)/#) { return String(localized: "Weekdays from \(String(m.1))") }
        if let m = part.wholeMatch(of: #/Daily ([\d:–]+)/#) { return String(localized: "Daily \(String(m.1))") }
        if let m = part
            .wholeMatch(of: #/sign up from ([\d:]+)/#) { return String(localized: "sign up from \(String(m.1))") }
        if let m = part.wholeMatch(of: #/Usually (\w+)/#), let d = day(m.1) { return String(localized: "Usually \(d)") }
        if let m = part.wholeMatch(of: #/(.+) outside school holidays/#), let d = days(String(m.1), locale: locale) {
            return String(localized: "\(d) outside school holidays")
        }
        // days and times, joined by "," "&" and "or"
        var out = ""
        for m in part.matches(of: #/[\d:–]+|\w+|[^\w]+/#) {
            if m.0 == "or" { out += String(localized: "or") }
            else if m.0 == " & " { out += " " + String(localized: "and") + " " }
            else if let d = day(m.0) { out += d } else if m.0.wholeMatch(of: #/[\d:–]+|,? /#) != nil { out += m.0 }
            else { return nil }
        }
        return out
    }
}
