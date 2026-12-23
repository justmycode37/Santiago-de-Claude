import AVFoundation
import SwiftUI

/// The add-ons Santiago has (src/extensions/ in the web app). The fundamentals — the map, search, journeys, live data,
/// walking routes, Settings — are always there; an add-on is a feature the traveller gets, switches off and removes.
enum Addon: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Raw values are the web app's add-on ids.
    case station3D = "station-3d"
    case ar
    case events
    case places
    case fares
    case hiking
    case ski
    case mtb

    var id: String { rawValue }

    /// Name, as written on the Add-ons screen, in the app's language.
    var name: String {
        switch self {
        case .station3D: return String(localized: "3D stations")
        case .ar: return String(localized: "AR camera")
        case .events: return String(localized: "Community events")
        case .places: return String(localized: "Places on the map")
        case .fares: return String(localized: "Fare optimizer")
        case .hiking: return String(localized: "Hiking")
        case .ski: return String(localized: "Ski areas")
        case .mtb: return String(localized: "Mountain biking")
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .station3D: return "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor."
        case .ar: return "Your stop, your bus and the way, through the camera."
        case .events: return "Language cafés, free meals, workshops and meetups on the map."
        case .places: return "Toilets, drinking water, help, health and more as map icons."
        case .fares: return "Which travelcard or saver ticket would pay off for you."
        case .hiking: return "Swiss hiking routes and your GPX hikes, with the journey to the start."
        case .ski: return "Pistes, lifts and the quickest way on skis to a hut or a lift."
        case .mtb: return "Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift."
        }
    }

    var details: LocalizedStringKey {
        switch self {
        case .station3D:
            return "Open a layout from a railway platform or a journey walk or change. See mapped tracks, platforms and station access. Journey walks show their routed path, steps and floor changes. Detailed stations including Bern and Zürich HB also show coaches."
        case .ar:
            return "One “AR” button per journey that travels with you: it finds the stop and the vehicle of your next ride by reading signs and displays, says where to get off, and points the last walk to the door. The camera picture stays on your phone."
        case .events:
            return "Community events and programmes across Switzerland as cards on the map, with their own page and a journey there. Adds “Language courses” to the search for newcomers and event filters to its settings."
        case .places:
            return "Public toilets (with fees, wheelchair access and Eurokey), drinking water, pharmacies, help and advice, benches and more across Switzerland, as icons on the map with a card each. Pick which kinds under Map layers. The search finds places without it."
        case .fares:
            return "Confirm the trips you take and keep them on this device (Trip history); the fare suggestions then compare what they cost with a GA, a Half Fare Travelcard, a regional pass and saver day passes."
        case .hiking:
            return "Switzerland’s signed hiking routes (SchweizMobil, through swisstopo) and hikes you import from GPX files. Each shows its trail on the map with its start and end, its length, climb, walking time and height profile, and plans the journey to its start. Find them under “Hikes” in the search."
        case .ski:
            return "In a Swiss ski area the map shows its runs (blue, red, black, ski routes), its lifts and its restaurants. Tap a restaurant or a lift, or Ski route on a place’s card, for the quickest way there down the runs and up the lifts from where you are, at your own speed and on the runs you take. With Lift busyness on, lifts also say whether they are open and about how long the wait is. Switched on in its settings, it measures how fast you ski on blue, red and black runs from your location, kept only on this device, and can plan with that speed. In the biggest areas, Piste map opens the area’s own piste map with you on it."
        case .mtb:
            return "In a Swiss bike area the map shows its trails by difficulty (S0 to S5), the lifts that take bikes, and its restaurants, bike shops, rental and repair stations. Tap one, or Bike route on a place’s card, for the quickest way there on the trails and up the lifts from where you are, at your own speed and on the trails you ride, with the metres up and down. Switched on in its settings, it measures how fast you ride and climb from your location, kept only on this device, and can plan with that speed."
        }
    }

    var symbol: String {
        switch self {
        case .station3D: return "cube.transparent"
        case .ar: return "camera.viewfinder"
        case .events: return "calendar"
        case .places: return "mappin.and.ellipse"
        case .fares: return "creditcard"
        case .hiking: return "figure.hiking"
        case .ski: return "figure.skiing.downhill"
        case .mtb: return "figure.outdoor.cycle"
        }
    }

    /// The tile's colour; sun is that of walks, so of hikes (its glyph is navy).
    var color: MapColor {
        switch self {
        case .station3D, .fares, .ski, .mtb: return .navy
        case .ar, .places: return .rose
        case .events: return .tang
        case .hiking: return .sun
        }
    }

    /// What it uses of the phone, told on its page before it is got.
    var needs: [AddonNeed] {
        switch self {
        case .station3D: return [.download]
        case .ar: return [.camera, .location]
        case .events, .fares: return []
        case .places, .hiking: return [.download]
        case .ski, .mtb: return [.location, .download]
        }
    }

    /// What it asks the engine for (shown in developer mode).
    var engineUse: String? {
        switch self {
        case .station3D: return "the train’s coaches and how full they are"
        case .ar: return "which vehicles are about to stop, to tell yours from the others"
        case .events, .places, .fares, .hiking, .ski, .mtb: return nil
        }
    }

    /// Why this device cannot have it, or nil.
    var problem: LocalizedStringKey? {
        needs.contains(.camera) && AVCaptureDevice.default(for: .video) == nil ? "This device has no camera the app can use." : nil
    }
}

/// Something an add-on uses.
enum AddonNeed: Hashable {
    case camera, location, download

    var title: LocalizedStringKey {
        switch self {
        case .camera: return "Camera"
        case .location: return "Location"
        case .download: return "Internet"
        }
    }

    func note(_ addon: Addon) -> LocalizedStringKey {
        switch self {
        case .camera: return "The app asks the first time. The picture stays on your iPhone."
        case .location: return addon == .ar ? "To know which stop and which vehicles are near you." : "To find the way from where you are."
        case .download: return "Its data is loaded when you look at it, and kept for a while."
        }
    }

    var symbol: String {
        switch self {
        case .camera: return "camera.fill"
        case .location: return "location.fill"
        case .download: return "arrow.down.circle.fill"
        }
    }

    var color: MapColor {
        switch self {
        case .camera: return .rose
        case .location: return .navy
        case .download: return .tang
        }
    }
}
