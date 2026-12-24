import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
/// What is said of a place on the map in whole sentences: the app's own and those of others.
struct PlaceNotesTests {
    private let own = "Shown at the middle of the station, the exact spot is not recorded."

    @Test func nothingIsSaidOfAPlaceWithoutWords() {
        #expect(PlaceNotes.shown("-") == "" && PlaceNotes.shown("") == "")
        #expect(PlaceNotes.shown("Auf Sockel · \(own)") == "Auf Sockel · \(own)")
    }

    @Test func onlyWhatIsSurelyInAnotherLanguageIsOfferedForTranslation() {
        let german = "Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis", french = "Gratuit de 8h à 20h, payant de 20h à 8h"
        #expect(PlaceNotes.foreign([german, ""], language: "de") == nil)
        #expect(PlaceNotes.foreign([german, ""], language: "fr") == german)
        #expect(PlaceNotes.foreign([french, own], language: "de") == french, "the app says its own sentences in the language itself")
        #expect(PlaceNotes.foreign([own], language: "ar") == nil)
        #expect(PlaceNotes.foreign(["Beside the lifts to the platforms"], language: "en-GB") == nil)
        for short in ["Marktplatz", "18 hole Par 72", "-", ""] { #expect(PlaceNotes.foreign([short], language: "it") == nil, "\(short)") }
    }

    /// The sentences the web's tools write of every kind of place that has a tap or showers.
    @Test func theAppsOwnSentencesAreKnown() {
        for host in ["campsite", "caravan site"] {
            for what in ["Drinking water", "Showers"] { #expect(PlaceNotes.all.contains("\(what) of this \(host).")) }
        }
        #expect(PlaceNotes.all.count == 24)
    }
}
