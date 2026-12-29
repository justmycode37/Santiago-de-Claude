import CoreLocation
import Foundation

/// The engine's walking directions in the language of the app. It writes them in English, by a small grammar ("Turn left
/// and take the stairs up to level 1 (24 steps)"); each part is looked up and put together again. A sentence that does not
/// fit the grammar stays as the engine wrote it.
nonisolated enum WalkWords {
    static func local(_ text: String) -> String {
        AppText.language.code == "en" ? text : translated(text) ?? text
    }

    static func translated(_ text: String) -> String? {
        guard let m = text
            .wholeMatch(of: #/(Turn left|Turn right|Bear left|Bear right|Turn sharp left|Turn sharp right) and (.+)/#)
        else { return action(text) }
        guard let turn = turn(m.1), let then = action(m.2.prefix(1).uppercased() + m.2.dropFirst()) else { return nil }
        // (every action starts with a word that is written small within a sentence, or with a number)
        return String(localized: "\(turn) and \(then.prefix(1).lowercased() + then.dropFirst())")
    }

    private static func turn(_ s: Substring) -> String? {
        switch s {
        case "Turn left": String(localized: "Turn left")
        case "Turn right": String(localized: "Turn right")
        case "Bear left": String(localized: "Bear left")
        case "Bear right": String(localized: "Bear right")
        case "Turn sharp left": String(localized: "Turn sharp left")
        case "Turn sharp right": String(localized: "Turn sharp right")
        default: nil
        }
    }

    private static func action(_ s: String) -> String? {
        fixed(s) ?? start(s) ?? walk(s) ?? cross(s) ?? climb(s)
    }

    private static func fixed(_ s: String) -> String? {
        switch s {
        case "Start": String(localized: "Start here")
        case "Enter the building": String(localized: "Enter the building")
        case "Exit the building": String(localized: "Exit the building")
        case "Go through the entrance into the building": String(localized: "Go through the entrance into the building")
        case "Enter the underpass": String(localized: "Enter the underpass")
        case "Leave the underpass": String(localized: "Leave the underpass")
        case "Go through the entrance into the underpass": String(
                localized: "Go through the entrance into the underpass"
            )
        case "Change floor here (stairs or lift not mapped)": String(
                localized: "Change floor here (stairs or lift not mapped)"
            )
        case "Cross the street": String(localized: "Cross the street")
        case "Cross the street at the zebra crossing": String(localized: "Cross the street at the zebra crossing")
        case "Cross the street at the traffic lights": String(localized: "Cross the street at the traffic lights")
        default: nil
        }
    }

    private static func start(_ s: String) -> String? {
        if let m = s.wholeMatch(of: #/Head ([a-z-]+)/#) { return compass(m.1).map { String(localized: "Head \($0)") } }
        guard let m = s.wholeMatch(of: #/Start on level ([^\s,]+)(?:, heading ([a-z-]+))?/#) else { return nil }
        guard let to = m.2 else { return String(localized: "Start on level \(floor(m.1))") }
        return compass(to).map { String(localized: "Start on level \(floor(m.1)), heading \($0)") }
    }

    /// "−1", its sign with it in Arabic and Hebrew too.
    private static func floor(_ s: Substring) -> String {
        SignedNumber.kept(
            String(s),
            isRightToLeft: AppText.language.isRightToLeft
        )
    }

    /// "Head north-east": where `b` lies from `a`, as the crow flies.
    static func towards(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> String? {
        let east = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) / 2 * .pi / 180)
        let north = b.latitude - a.latitude
        guard east != 0 || north != 0 else { return nil }
        let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        let turn = atan2(east, north) / (.pi / 4)
        return compass(Substring(names[(Int(turn.rounded()) + 8) % 8])).map { String(localized: "Head \($0)") }
    }

    private static func compass(_ s: Substring) -> String? {
        switch s {
        case "north": String(localized: "north")
        case "north-east": String(localized: "north-east")
        case "east": String(localized: "east")
        case "south-east": String(localized: "south-east")
        case "south": String(localized: "south")
        case "south-west": String(localized: "south-west")
        case "west": String(localized: "west")
        case "north-west": String(localized: "north-west")
        default: nil
        }
    }

    private static func walk(_ s: String) -> String? {
        if let m = s
            .wholeMatch(of: #/Continue for ([\d.]+ k?m)/#) { return String(localized: "Continue for \(String(m.1))") }
        if let m = s
            .wholeMatch(of: #/Take the moving walkway \(([\d.]+ k?m)\)/#)
        {
            return String(localized: "Take the moving walkway (\(String(m.1)))")
        }
        // (the level comes after the way: "Walk 40 m along Aarstrasse on level 1")
        guard let m = s.wholeMatch(of: #/Walk ([\d.]+ k?m)(?: (.+?))??(?: on level (\S+))?/#), let out = walk(
            String(m.1),
            m.2
        ) else { return nil }
        return m.3.map { String(localized: "\(out) on level \(floor($0))") } ?? out
    }

    private static func walk(_ far: String, _ way: Substring?) -> String? {
        guard let way else { return String(localized: "Go \(far) on foot") }
        switch way {
        case "along the platform": return String(localized: "Walk \(far) along the platform")
        case "along the road": return String(localized: "Walk \(far) along the road")
        case "through the underpass": return String(localized: "Walk \(far) through the underpass")
        case "through the tunnel": return String(localized: "Walk \(far) through the tunnel")
        case "across the bridge": return String(localized: "Walk \(far) across the bridge")
        case "through the passage": return String(localized: "Walk \(far) through the passage")
        case "across the square": return String(localized: "Walk \(far) across the square")
        case "across the hall": return String(localized: "Walk \(far) across the hall")
        case "across the footbridge": return String(localized: "Walk \(far) across the footbridge")
        case "under the arcades": return String(localized: "Walk \(far) under the arcades")
        default: break
        }
        guard let n = way.wholeMatch(of: #/(under the arcades along|along|through|across) (.+)/#),
              !n.2.hasPrefix("the ") else { return nil }
        let name = String(n.2)
        switch n.1 {
        case "along": return String(localized: "Walk \(far) along \(name)")
        case "through": return String(localized: "Walk \(far) through \(name)")
        case "across": return String(localized: "Walk \(far) across \(name)")
        default: return String(localized: "Walk \(far) under the arcades along \(name)")
        }
    }

    private static func cross(_ s: String) -> String? {
        guard let m = s.wholeMatch(of: #/Cross (.+?)(?: at the (zebra crossing|traffic lights))?/#),
              !m.1.hasPrefix("the ") else { return nil }
        let name = String(m.1)
        return switch m.2 {
        case "zebra crossing": String(localized: "Cross \(name) at the zebra crossing")
        case "traffic lights": String(localized: "Cross \(name) at the traffic lights")
        default: String(localized: "Cross \(name)")
        }
    }

    /// "Take the stairs up to level 1 (24 steps)", "Take the lift", "Go up to level 1 (stairs or lift not mapped)"; a lift whose
    /// floor is not known goes "to Bahnhofplatz".
    private static func climb(_ s: String) -> String? {
        if let m = s.wholeMatch(of: #/(Take the lift)(?: (up|down))? to (?!ground level$|level \S+$)(.+)/#),
           let out = way(
               m.1,
               m.2
           ) { return String(localized: "\(out), to \(String(m.3))") }
        guard let m = s
            .wholeMatch(
                of: #/(Take the stairs|Take the escalator|Take the ramp beside the stairs|Take the ramp|Take the lift|Go)(?: (up|down))?(?: to (ground level|level (\S+)))?(?: \((.+)\))?/#
            ),
            var out = way(m.1, m.2) else { return nil }
        if let level = m.4 { out = String(localized: "\(out) to level \(floor(level))") }
        else if m.3 != nil { out = String(localized: "\(out) to ground level") }
        guard let more = m.5 else { return out }
        if more == "stairs or lift not mapped" { return "\(out) (\(String(localized: "stairs or lift not mapped")))" }
        if let steps = more.wholeMatch(of: #/(\d+) steps?/#),
           let n = Int(steps.1) { return "\(out) (\(String(localized: "\(n) steps")))" }
        return more.wholeMatch(of: #/[\d.]+ k?m/#) == nil ? nil : "\(out) (\(more))"
    }

    private static func way(_ by: Substring, _ to: Substring?) -> String? {
        let up = to.map { $0 == "up" }
        return switch by {
        case "Take the stairs":
            up
                .map { $0 ? String(localized: "Take the stairs up") : String(localized: "Take the stairs down") } ??
                String(localized: "Take the stairs")
        case "Take the escalator":
            up
                .map { $0 ? String(localized: "Take the escalator up") : String(localized: "Take the escalator down")
                } ??
                String(localized: "Take the escalator")
        case "Take the ramp":
            up
                .map { $0 ? String(localized: "Take the ramp up") : String(localized: "Take the ramp down") } ??
                String(localized: "Take the ramp")
        case "Take the ramp beside the stairs":
            up
                .map {
                    $0 ? String(localized: "Take the ramp beside the stairs up") :
                        String(localized: "Take the ramp beside the stairs down")
                } ??
                String(localized: "Take the ramp beside the stairs")
        case "Take the lift":
            up
                .map { $0 ? String(localized: "Take the lift up") : String(localized: "Take the lift down") } ??
                String(localized: "Take the lift")
        case "Go": up.map { $0 ? String(localized: "Go up") : String(localized: "Go down") }
        default: nil
        }
    }
}
