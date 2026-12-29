import Testing
@testable import Santiago

// LOGIC_TEST
struct PhotoCreditTests {
    @Test(arguments: [
        ("https://commons.wikimedia.org/wiki/Special:FilePath/Sakura.jpg?width=400", "Sakura.jpg"),
        (
            "https://commons.wikimedia.org/wiki/Special:FilePath/Bern%20-%20Caf%C3%A9%3F.jpg?width=400",
            "Bern%20-%20Caf%C3%A9%3F.jpg"
        ),
        ("https://commons.wikimedia.org/wiki/File:Zytglogge.jpg", "Zytglogge.jpg"),
        ("https://upload.wikimedia.org/wikipedia/commons/a/ab/Zytglogge_Bern.jpg", "Zytglogge_Bern.jpg"),
        (
            "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Zytglogge_Bern.jpg/400px-Zytglogge_Bern.jpg",
            "Zytglogge_Bern.jpg"
        ),
    ])
    func aFileOfCommonsHasItsPageThere(_ photo: String, _ file: String) {
        let from = PhotoCredit(photo: photo)
        #expect(from?.name == "Wikimedia Commons")
        #expect(from?.page.absoluteString == "https://commons.wikimedia.org/wiki/File:" + file)
    }

    /// What the app itself asks for, from a name as Wikidata and OpenStreetMap have it.
    @Test(arguments: [
        ("File:Turm/Bern.jpg", "Turm%2FBern.jpg"),
        ("Was ist das? 100%.jpg", "Was%20ist%20das%3F%20100%25.jpg")
    ])
    func theAppsOwnAddressesAreRead(_ file: String, _ encoded: String) {
        #expect(PhotoCredit(photo: PlaceEnrichment.commonsFile(file))?.page
            .absoluteString == "https://commons.wikimedia.org/wiki/File:" + encoded)
    }

    @Test(arguments: [
        ("https://www.kornhauskeller.ch/bilder/saal.jpg", "kornhauskeller.ch"),
        ("https://i.imgur.com/abc.png", "i.imgur.com"),
        ("https://upload.wikimedia.org/wikipedia/en/a/ab/Logo.png", "upload.wikimedia.org"),
        ("https://commons.wikimedia.org@example.org/wiki/File:A.jpg", "example.org"),
        ("https://commons.wikimedia.org.example.org/wiki/File:A.jpg", "commons.wikimedia.org.example.org"),
    ])
    func anyOtherPhotoNamesItsWebsite(_ photo: String, _ host: String) {
        let from = PhotoCredit(photo: photo)
        #expect(from?.name == host)
        #expect(from?.page.absoluteString == photo)
    }

    @Test(arguments: ["", "photo.jpg", "http://example.org/a.jpg", "javascript:alert(1)", "file:///etc/passwd"])
    func nothingElseIsLinked(_ photo: String) {
        #expect(PhotoCredit(photo: photo) == nil)
    }
}
