import SwiftUI

/// Something the app is made with or shows that others made: named in Settings › Acknowledgements, with the notice its licence asks for.
/// Names, notices and licences are not translated; what it is used for is.
struct Acknowledgement: Identifiable {
    struct Page: Identifiable {
        let title: String
        let url: URL
        var id: URL { url }
    }

    let name: String
    /// What the app has or shows of it.
    let use: LocalizedStringKey
    /// What was changed (Apache 2.0, 4b; ODbL, 4.3; CC BY 4.0, 3a).
    var change: LocalizedStringKey?
    /// The notice as its owner words it.
    let notice: String
    /// The licence's name, nil where only the notice or the owner's terms count.
    var licence: String?
    /// Licence texts that come with the app (Resources/Data/Licences).
    var text: LicenceText?
    /// What stands after the licence's text.
    var exception: String?
    let pages: [Page]
    var id: String { name }

    /// Where the photos of Explore are listed.
    static let photos = "Wikimedia Commons"
}

/// A licence whose text the app has with it, as its publisher wrote it.
enum LicenceText: String, CaseIterable {
    case apache = "apache-2.0", odbl = "odbl-1.0", maplibre = "maplibre-bsd-2"

    struct Paragraph: Equatable {
        var text: String
        var isHeading = false
    }

    /// The text without the line ends of its plain-text file: a paragraph fills the screen, whatever the size of the letters.
    static func paragraphs(_ file: String) -> [Paragraph] {
        file.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .split(separator: "")
            .map { lines in
                let text = lines.joined(separator: " "), words = text.drop { $0 == "#" }
                return Paragraph(text: words.trimmingCharacters(in: .whitespaces), isHeading: words.count < text.count)
            }
    }

    func load() -> [Paragraph] {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "txt")
                ?? Bundle.main.url(forResource: rawValue, withExtension: "txt", subdirectory: "Data/Licences"),
              let file = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Self.paragraphs(file)
    }
}

extension Acknowledgement {
    private static func page(_ title: String, _ address: String) -> Page { Page(title: title, url: URL(string: address)!) }

    static let data: [Acknowledgement] = [
        .init(name: "OpenStreetMap",
              use: "Places, walking routes with their stairs and entrances, railway tunnels, how bridges are built, cableways in 3D (how many people they carry, which ones no longer run, two new lines, and the halls of new stations), stations in 3D, shelter at stops, and part of the stop positions and line colours.",
              change: "Merged with other sources, shortened and converted. What was made from OpenStreetMap is available under the same licence.",
              notice: "© OpenStreetMap contributors", licence: "Open Database License (ODbL) 1.0", text: .odbl,
              pages: [page("openstreetmap.org/copyright", "https://www.openstreetmap.org/copyright")]),
        .init(name: "opentransportdata.swiss",
              use: "The timetable, delays and platforms, stops, train formations and how full trains are expected to be.",
              notice: "Source: opentransportdata.swiss",
              pages: [page("opentransportdata.swiss", "https://opentransportdata.swiss/en/terms-of-use/")]),
        .init(name: "swisstopo",
              use: "The map and its satellite pictures, addresses and building entrances (Amtliches Gebäudeadressverzeichnis), names of towns, mountains and lakes, heights, and in 3D the land, buildings, bridges, cableways, trees, and the platforms and tracks of stations.",
              notice: "© swisstopo",
              pages: [page("swisstopo.admin.ch", "https://www.swisstopo.admin.ch/"),
                      page("geo.admin.ch", "https://www.geo.admin.ch/en/general-terms-of-use-fsdi")]),
        .init(name: "Amtliche Vermessung",
              use: "In 3D, how wide bridges are and where their piers stand, in the cantons whose cadastral survey is open.",
              change: "Merged with other sources, shortened and converted.",
              notice: "Quelle: Amtliche Vermessung (AG, AI, AR, BE, BL, BS, FR, GE, GL, GR, SH, SO, SZ, TG, TI, UR, VS, ZG, ZH, FL)",
              pages: [page("geodienste.ch", "https://geodienste.ch/services/av")]),
        .init(name: "Wikipedia, Wikidata",
              use: "In 3D, how some three hundred well-known bridges are built: their kind, spans and height.",
              notice: "Wikipedia, Wikidata",
              pages: [page("de.wikipedia.org", "https://de.wikipedia.org/"), page("fr.wikipedia.org", "https://fr.wikipedia.org/"), page("wikidata.org", "https://www.wikidata.org/")]),
        .init(name: "Bundesamt für Verkehr BAV",
              use: "Cableways with a federal licence in 3D: their stations and supports.",
              change: "Merged with other sources, shortened and converted.",
              notice: "© Bundesamt für Verkehr BAV",
              pages: [page("geocat.ch", "https://www.geocat.ch/datahub/dataset/43a660c0-baa2-4366-ad04-a458afe1ec2c"), page("bav.admin.ch", "https://www.bav.admin.ch/de/seilbahnen")]),
        .init(name: "SchweizMobil",
              use: "The hiking routes and their map.",
              notice: "© ASTRA, Kantone, SchweizMobil, swisstopo",
              pages: [page("schweizmobil.ch", "https://schweizmobil.ch/")]),
        .init(name: "Open Government Data",
              use: "Toilets, drinking water, defibrillators and other places of public bodies and companies, and platforms, clocks and signs of stations in 3D.",
              change: "Merged with other sources, shortened and converted.",
              notice: "SBB · Velospot · Kanton Bern · Kanton Basel-Stadt · Kanton Basel-Landschaft · Stadt Zürich · Ville de Genève · Stadt Luzern · Stadt St.Gallen · Stadt Zug · Stadt Biel",
              licence: "Creative Commons Attribution 4.0 (Kanton Basel-Stadt, Stadt St.Gallen)",
              pages: [page("opendata.swiss", "https://opendata.swiss/en/terms-of-use"), page("CC BY 4.0", "https://creativecommons.org/licenses/by/4.0/")]),
        .init(name: "ISOS",
              use: "The historic towns in Explore, from the federal inventory of townscapes worth protecting.",
              // author, title and link to the data, as its terms ask (docs/explore.md)
              notice: "© Bundesamt für Kultur BAK, Bern: ISOS - Bundesinventar der schützenswerten Ortsbilder der Schweiz von nationaler Bedeutung ab 2021 - Ortsbildaufnahmen",
              pages: [page("geocat.ch", "https://www.geocat.ch/datahub/dataset/954451d0-f68a-4785-92e1-60aff077dd91"), page("bak.admin.ch", "https://www.bak.admin.ch/isos")]),
        .init(name: "Opendata.ch",
              use: "Ticket prices, and train details that our server does not have.",
              notice: "transport.opendata.ch",
              pages: [page("transport.opendata.ch", "https://transport.opendata.ch/")]),
        .init(name: "LiftRadar, infosnow",
              use: "Whether ski lifts are open.",
              notice: "infosnow via LiftRadar", licence: "Creative Commons Attribution 4.0",
              pages: [page("liftradar.eu", "https://liftradar.eu/"), page("CC BY 4.0", "https://creativecommons.org/licenses/by/4.0/")]),
        .init(name: photos,
              use: "Photos of places and stops. The page of each photo there names its author and licence. Those of Explore are listed below.",
              change: "Cut to size and made smaller, darker where words stand on them, and some blurred towards their lower edge.",
              notice: "Wikimedia Commons",
              pages: [page("commons.wikimedia.org", "https://commons.wikimedia.org/")]),
        .init(name: "Giles Laurent",
              use: "The photo of Château de Chillon in the tour.",
              change: "Cropped and made smaller.",
              notice: "Photo by Giles Laurent, Wikimedia Commons", licence: "Creative Commons Attribution-ShareAlike 4.0",
              pages: [page("commons.wikimedia.org", "https://commons.wikimedia.org/wiki/File:001_Chateau_de_Chillon_and_Dents_du_Midi_Photo_by_Giles_Laurent.jpg"),
                      page("CC BY-SA 4.0", "https://creativecommons.org/licenses/by-sa/4.0/")]),
        .init(name: "Panoramax",
              use: "Photos of stops, which Scan compares with the camera’s picture. The photo it shows has its author with it.",
              change: "Made smaller.",
              notice: "Panoramax", licence: "Creative Commons Attribution-ShareAlike 4.0",
              pages: [page("panoramax.fr", "https://panoramax.fr/"), page("CC BY-SA 4.0", "https://creativecommons.org/licenses/by-sa/4.0/")]),
        .init(name: "Google Translate",
              use: "Automatic translations of the app’s texts into languages other than English, German, French and Italian.",
              notice: "Google Translate",
              pages: [page("translate.google.com", "https://translate.google.com/")]),
    ]

    static let software: [Acknowledgement] = [
        .init(name: "DINOv2",
              use: "Recognises stops by their photos in Scan (ViT-S/14).",
              change: "The model’s weights were converted to Core ML and made smaller, and a step that shortens its result was added.",
              notice: "Copyright (c) Meta Platforms, Inc. and affiliates.", licence: "Apache License 2.0", text: .apache,
              pages: [page("github.com/facebookresearch/dinov2", "https://github.com/facebookresearch/dinov2")]),
        .init(name: "MapLibre Native",
              use: "Draws the map.",
              notice: "Copyright (c) 2021 MapLibre contributors\nCopyright (c) 2018-2021 MapTiler.com\nCopyright (c) 2014-2020 Mapbox", licence: "BSD 2-Clause License", text: .maplibre,
              pages: [page("maplibre.org", "https://maplibre.org/")]),
        .init(name: "Draco",
              use: "The format in which the shapes of swisstopo’s 3D buildings are packed.",
              change: "Written anew in Swift, and only the part that reads them.",
              notice: "Copyright 2016 The Draco Authors (Google LLC)", licence: "Apache License 2.0", text: .apache,
              pages: [page("github.com/google/draco", "https://github.com/google/draco")]),
        .init(name: "SwiftProtobuf",
              use: "Reads and writes the messages to and from our server.",
              notice: "Copyright (c) 2014 - 2016 Apple Inc. and the project authors", licence: "Apache License 2.0 with Runtime Library Exception", text: .apache,
              exception: """
              Runtime Library Exception to the Apache 2.0 License: As an exception, if you use this Software to compile your source code and portions of this \
              Software are embedded into the binary product as a result, you may redistribute such product without providing attribution as would \
              otherwise be required by Sections 4(a), 4(b) and 4(d) of the License.
              """,
              pages: [page("github.com/apple/swift-protobuf", "https://github.com/apple/swift-protobuf")]),
        .init(name: "YOLOX",
              use: "Finds vehicles in the camera’s picture (YOLOX-tiny).",
              change: "The model’s weights were converted to Core ML and made smaller.",
              notice: "Copyright (c) 2021-2022 Megvii Inc. All rights reserved.", licence: "Apache License 2.0", text: .apache,
              pages: [page("github.com/Megvii-BaseDetection/YOLOX", "https://github.com/Megvii-BaseDetection/YOLOX")]),
    ]

    static func named(_ name: String) -> Acknowledgement? { (data + software).first { $0.name == name } }
}
