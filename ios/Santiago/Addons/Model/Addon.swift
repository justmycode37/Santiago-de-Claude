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

    var id: String { rawValue }

    /// Name, as written on the Add-ons screen (a key of the string catalog).
    var name: String {
        switch self {
        case .station3D: return "3D stations"
        case .ar: return "AR camera"
        case .events: return "Community events"
        case .places: return "Places on the map"
        case .fares: return "Fare optimizer"
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .station3D: return "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor."
        case .ar: return "Your stop, your bus and the way, through the camera."
        case .events: return "Language cafés, free meals, workshops and meetups on the map."
        case .places: return "Toilets, drinking water, help, health and more as map icons."
        case .fares: return "Which travelcard or saver ticket would pay off for you."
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
        }
    }

    var symbol: String {
        switch self {
        case .station3D: return "cube.transparent"
        case .ar: return "camera.viewfinder"
        case .events: return "calendar"
        case .places: return "mappin.and.ellipse"
        case .fares: return "creditcard"
        }
    }

    /// The tile's colour (glyphs on sun are navy).
    var color: MapColor {
        switch self {
        case .station3D, .fares: return .navy
        case .ar, .places: return .rose
        case .events: return .tang
        }
    }

    /// What it uses of the phone, told on its page before it is got.
    var needs: [AddonNeed] {
        switch self {
        case .station3D: return [.download]
        case .ar: return [.camera, .location]
        case .events, .fares: return []
        case .places: return [.download]
        }
    }

    /// What it asks the engine for (shown in developer mode).
    var engineUse: String? {
        switch self {
        case .station3D: return "the train’s coaches and how full they are"
        case .ar: return "which vehicles are about to stop, to tell yours from the others"
        case .events, .places, .fares: return nil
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

    var note: LocalizedStringKey {
        switch self {
        case .camera: return "The app asks the first time. The picture stays on your iPhone."
        case .location: return "To know which stop and which vehicles are near you."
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
