import CoreLocation
import Foundation

/// What there is to read on a level: its platforms' numbers and sectors, what its passages are called, its shops and its ways out. The shared rules say what stands where, and from which zoom to which it is read.
nonisolated struct LevelSign: Sendable, Equatable {
    /// `island`: two platforms with one floor between their tracks, as they are written on site ("41/42"). `up`: a flight from under the street that comes out there.
    enum Kind: String, Sendable, Decodable {
        case platform, island, sector, passage, shop, exit, up, toilets, lockers, info, meeting = "meeting-point",
             tickets
    }
    let floor: Int, kind: Kind, text: String
    let place: CLLocationCoordinate2D
    /// Of a platform: the number of its stop (UIC).
    let stop: String?
    let zooms: ZoomSpan

    static func == (a: Self,
                    b: Self) -> Bool
    {
        a.floor == b.floor && a.kind == b.kind && a.text == b.text && a.place.latitude == b.place
            .latitude && a.place.longitude == b.place.longitude
    }
}

/// What a level is called in a list: by its platforms, which is what one looks for; else as the station calls it.
nonisolated struct LevelName: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case platform, platforms, place, level }
    let kind: Kind, text: String

    var said: String {
        switch kind {
        case .platform: String(localized: "Platform \(text)")
        case .platforms: String(localized: "Platforms \(text)")
        case .level: String(localized: "Level \(text)")
        case .place: StationRouter.placeName(text)
        }
    }
}
