import CoreLocation
import Foundation

/// A place the traveller can search for, save, or travel from and to: a stop, an address, a point of interest, a
/// dropped pin or the current position. The one type search, saved places and the journey planner share.
nonisolated struct AppPlace: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case stop, address, poi, pin, currentLocation, event }

    var id: String
    /// Its own name, else one of the app's words, in the language the app is in now.
    var name: String {
        get { ownName?.shown ?? given }
        set { (given, ownName) = (newValue, nil) }
    }
    private var given: String
    private(set) var ownName: OwnName?
    /// A second line: locality, street, category.
    var subtitle: String?
    var latitude: Double
    var longitude: Double
    var kind: Kind
    /// The engine's id for a station ("st:Parentch:1:sloid:7000") or place, when it has one.
    var kanteID: String?
    /// Deliberately absent from CodingKeys. A restored station is private.
    var isPublicStation = false
    /// An SF Symbol for the place.
    var symbol: String?
    /// Category words, e.g. "restaurant".
    var category: String?
    /// What else is known (opening hours, phone, website, photo URL …), keys as the engine's PoiInfo.
    var info: [String: String]?

    var coordinate: CLLocationCoordinate2D {
        get { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        set { latitude = newValue.latitude; longitude = newValue.longitude }
    }

    private enum CodingKeys: String, CodingKey {
        case id, given = "name", ownName, subtitle, latitude, longitude, kind, kanteID, symbol, category, info
    }

    /// (`ownName`: goes before `name`)
    init(
        id: String = UUID().uuidString,
        name: String = "",
        ownName: OwnName? = nil,
        subtitle: String? = nil,
        coordinate: CLLocationCoordinate2D,
        kind: Kind,
        kanteID: String? = nil,
        symbol: String? = nil,
        category: String? = nil,
        info: [String: String]? = nil
    ) {
        self.id = id
        given = ownName?.english ?? name
        self.ownName = ownName
        self.subtitle = subtitle
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.kind = kind
        self.kanteID = kanteID
        self.symbol = symbol
        self.category = category
        self.info = info
    }

    /// It is listed as near, or was picked as the nearest, nobody looked for it by its name: only the engine on this device is asked about it.
    var isNearest: Bool { info?["nearest"] != nil }
    func asNearest() -> AppPlace {
        var p = self
        p.info = (info ?? [:]).merging(["nearest": "1"]) { $1 }
        return p
    }

    static let hereID = "here"
    static func currentLocation(_ c: CLLocationCoordinate2D) -> AppPlace {
        AppPlace(id: hereID, name: "My location", coordinate: c, kind: .currentLocation, symbol: "location.fill")
    }

    /// The place as the engine's PlaceRef for planning.
    var kanteRef: Kante_V1_PlaceRef {
        var ref = Kante_V1_PlaceRef()
        ref.pos = Kante_V1_Coord(coordinate)
        if let kanteID { ref.id = kanteID }
        if kind != .currentLocation { ref.name = name }
        return ref
    }
}
