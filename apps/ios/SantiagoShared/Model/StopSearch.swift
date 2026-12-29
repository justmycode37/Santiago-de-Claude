import Foundation

/// Stops by their names, for choosing one in a widget's settings and in Shortcuts: from the list of stops that comes with the app, without
/// asking anybody.
nonisolated enum StopSearch {
    /// Those with every typed word at the start of one of theirs: the name itself first, then the names that start so, stations before
    /// stops, short names before long ones.
    static func find(_ typed: String, in pack: PlatformPack, limit: Int = 20) -> [OutsideStop] {
        let text = fold(typed), words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return [] }
        var found: [(rank: Int, length: Int, name: String, uic: Int)] = []
        for i in 0 ..< pack.count {
            let uic = pack.uics[i]
            guard uic > 8_500_000, uic < 8_600_000 else { continue } // (the engine's ids are those of Swiss numbers)
            let name = fold(pack.name(at: i))
            guard name.contains(words[0]) else { continue }
            let own = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            guard words.allSatisfy({ w in own.contains { $0.hasPrefix(w) } }) else { continue }
            let isTrain = pack.mode(at: i) == .train
            found.append((
                (name == text ? 0 : name.hasPrefix(text) ? 2 : 4) + (isTrain ? 0 : 1),
                name.count,
                pack.name(at: i),
                uic
            ))
        }
        return found.sorted { ($0.rank, $0.length, $0.name, $0.uic) < ($1.rank, $1.length, $1.name, $1.uic) }
            .prefix(limit).map { OutsideStop(
                uic: String($0.uic),
                name: $0.name
            ) }
    }

    static func stop(_ uic: String, in pack: PlatformPack) -> OutsideStop? {
        Int(uic).flatMap(pack.stop(uic:)).map { OutsideStop(uic: uic, name: $0.name) }
    }

    /// The one that is called so, whatever the accents and capitals; nil: none is.
    static func named(_ name: String, in pack: PlatformPack) -> OutsideStop? {
        find(name, in: pack).first { fold($0.name) == fold(name) }
    }

    private static func fold(_ s: String) -> String {
        s.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: nil
        ).trimmingCharacters(in: .whitespaces)
    }
}
