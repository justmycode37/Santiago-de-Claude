// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What the button beside the map knows of a station's levels: `levels.state` of the engine (docs/map-engine.md).
@MainActor struct MapLevelsTests {
    private func said(_ level: String, here: String = "null", byHand: Bool = false) -> String {
        #"""
        {"station":{"key":"zurich","name":"Zürich HB","floors":[
        {"id":0,"tag":"0","name":{"kind":"platforms","text":"3–18"}},
        {"id":-4,"tag":"−3","name":{"kind":"place","text":"Löwenstrasse"}}]},
        "level":\#(level),"here":\#(here),"byHand":\#(byHand),"none":[],"coming":null}
        """#
    }

    @Test func itShowsWhatTheEngineSays() {
        let l = MapLevels()
        l.take(said("-4", here: "-4"))
        #expect(l.station?.key == "zurich" && l.level == -4 && l.here == -4 && !l.isByHand)
        #expect(l.station?.floors.map(\.tag) == ["0", "−3"] && l.station?.floor(l.level)?.said == "Löwenstrasse")
        l.isListed = true
        l.take("no answer")
        #expect(l.station != nil && l.isListed)
        l.take(#"{"station":null,"level":null,"here":null,"byHand":false,"none":[],"coming":"bern"}"#)
        #expect(l.station == nil && l.level == nil && !l.isListed)
    }

    /// What was chosen is the engine's to say.
    @Test func aChoiceIsAskedFor() {
        let l = MapLevels()
        var asked: [MapLevels.Choice] = []
        l.chosen = { asked.append($0) }
        l.choose(0)
        #expect(asked.isEmpty, "at no station")
        l.take(said("null"))
        l.choose(-4)
        l.choose(nil)
        #expect(asked == [.init(station: "zurich", level: -4), .init(station: "zurich", level: nil)] && l.level == nil)
    }
}
