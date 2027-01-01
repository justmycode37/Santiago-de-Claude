// LOGIC_TEST
import NaturalLanguage
import XCTest
@testable import Santiago

/// Operators' texts in the language of the app (English in the tests), by a translator of the test's own.
final class OperatorTextsTests: XCTestCase {
    private let german = "Zwischen Bern und Thun ist die Strecke unterbrochen. Reisende benützen die Ersatzbusse."

    func testTheLanguagesOfTheCountryAreToldApart() async {
        let texts: [(String, NLLanguage)] = [
            (german, .german),
            ("La ligne est interrompue entre Lausanne et Vevey en raison d'un accident.", .french),
            ("La linea è interrotta tra Lugano e Chiasso a causa di un guasto.", .italian),
            ("The line is closed between Bern and Thun.", .english),
        ]
        for (text, language) in texts {
            let told = await OperatorTexts.language(of: text)
            XCTAssertEqual(told, language, text)
        }
    }

    func testAForeignTextIsTranslatedOnce() async {
        var asked = 0
        let texts = OperatorTexts { text, from, _ in
            asked += 1; return .some("\(from.languageCode?.identifier ?? ""): \(text.prefix(8))")
        }
        XCTAssertEqual(texts.shown(german), german, "as it was written until then")
        await texts.translate(german)
        await texts.translate(german)
        XCTAssertEqual(texts.shown(german), "de: Zwischen")
        XCTAssertTrue(texts.isTranslated(german))
        XCTAssertEqual(asked, 1)
        let english = "The line is closed between Bern and Thun."
        await texts.translate(english)
        XCTAssertEqual(asked, 1, "nothing to translate")
        XCTAssertFalse(texts.needsLanguages(english))
    }

    /// The same notice on several rows: one translation, and each of them waits for it.
    func testATextOnSeveralRowsIsTranslatedOnce() async {
        var asked = 0
        let texts = OperatorTexts { _, _, _ in
            asked += 1
            try? await Task.sleep(for: .milliseconds(100))
            return .some("There")
        }
        let rows = (0 ..< 3).map { _ in Task { await texts.translate(german); return texts.shown(german) } }
        for row in rows {
            let shown = await row.value
            XCTAssertEqual(shown, "There")
        }
        XCTAssertEqual(asked, 1)
    }

    func testLanguagesTheIPhoneHasToFetchAreOffered() async {
        var has = false
        let texts = OperatorTexts { _, _, _ in has ? .some("There") : .some(nil) }
        await texts.translate(german)
        XCTAssertTrue(texts.needsLanguages(german))
        XCTAssertEqual(texts.shown(german), german)
        has = true
        await texts.translate(german)
        XCTAssertFalse(texts.needsLanguages(german))
        XCTAssertEqual(texts.shown(german), "There")
        let none = OperatorTexts { _, _, _ in nil }
        await none.translate(german)
        XCTAssertFalse(none.needsLanguages(german), "a language it does not know is not offered")
    }
}
