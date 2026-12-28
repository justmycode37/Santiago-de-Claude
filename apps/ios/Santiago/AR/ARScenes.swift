#if DEBUG
    import CoreLocation
    import SwiftUI
    import UIKit

    /// The AR camera's scenes for `scripts/dev.sh shot`: the simulator has no camera, so a still picture plays its part and goes through the
    /// same readers. The pictures are those of the web's sign bench (`node tools/scan-ocr-bench/bench.mts --fetch` puts them into
    /// tools/cache), read from the Mac's disk; nothing of it is in the app. "ar-scan:/path/to/a.jpg" shows any other picture; without one a sign
    /// is drawn. Give the place with `--loc` (each scene names its own).
    struct ARScene {
        var picture: UIImage
        /// Where the camera looks.
        var heading = 0.0
        var pitch = 2.0
        var board: VehicleBoard?
        var denied = false
        /// The phone held another way: dev.sh shot … -- -ar.up right
        var up: ScreenEdge {
            switch UserDefaults.standard
                .string(forKey: "ar.up")
            { case "right": .right; case "bottom": .bottom; case "left": .left; default: .top
            }
        }
    }

    enum ARScenes {
        static var current: ARScene?

        static let all: [String: DebugScene.Run] = [
            // --loc 47.404744,8.60459 (Wallisellen, Neugut)
            "ar-scan": { app, file in show(app, ARScene(picture: picture(file, "007"), heading: 200), nil) },
            // a sign that says another place than GPS: any --loc in Bern
            "ar-conflict": { app, file in show(app, ARScene(picture: picture(file, "007")), nil) },
            // --loc 46.521334,6.636699 (Lausanne, Bessières: the 7 to St-François comes in)
            "ar-find-vehicle": { app, file in
                let ride = bessieres(dep: 60)
                let board = VehicleBoard(at: 0, entries: [
                    BoardEntry(
                        tripID: "T7",
                        serviceDate: "2026-12-23",
                        line: "7",
                        headsign: ride.destination,
                        state: .approaching,
                        etaS: 25,
                        dep: AppClock.shared.seconds + 25,
                        servesTo: true,
                        live: true
                    ),
                    BoardEntry(
                        tripID: "T6",
                        serviceDate: "2026-12-23",
                        line: "6",
                        headsign: "Lausanne, Maladière",
                        state: .approaching,
                        etaS: 180,
                        dep: AppClock.shared.seconds + 180,
                        servesTo: false,
                        live: true
                    ),
                    BoardEntry(
                        tripID: "T22",
                        serviceDate: "2026-12-23",
                        line: "22",
                        headsign: "Lausanne, Sallaz",
                        state: .approaching,
                        etaS: 400,
                        dep: AppClock.shared.seconds + 400,
                        servesTo: false,
                        live: true
                    ),
                ], complete: true)
                show(
                    app,
                    ARScene(picture: picture(file, "004"), heading: 60, board: board),
                    ARGuidanceContext(rides: [ride], destinationName: "Lausanne, Ouchy")
                )
            },
            // as ar-find-vehicle, for someone who waits for the 22
            "ar-not-yours": { app, file in
                var ride = bessieres(dep: 400)
                (ride.line, ride.destination, ride.tripID) = ("22", "Lausanne, Sallaz", "T22")
                let board = VehicleBoard(at: 0, entries: [
                    BoardEntry(
                        tripID: "T7",
                        serviceDate: "2026-12-23",
                        line: "7",
                        headsign: "Lausanne, St-François",
                        state: .approaching,
                        etaS: 25,
                        dep: AppClock.shared.seconds + 25,
                        servesTo: false,
                        live: true
                    ),
                    BoardEntry(
                        tripID: "T22",
                        serviceDate: "2026-12-23",
                        line: "22",
                        headsign: ride.destination,
                        state: .approaching,
                        etaS: 400,
                        dep: AppClock.shared.seconds + 400,
                        servesTo: true,
                        live: true
                    ),
                ], complete: true)
                show(
                    app,
                    ARScene(picture: picture(file, "004"), heading: 60, board: board),
                    ARGuidanceContext(rides: [ride], destinationName: "Lausanne, Sallaz")
                )
            },
            // --loc 46.5190,6.6345
            "ar-onboard": { app, file in
                show(
                    app,
                    ARScene(picture: picture(file, "004")),
                    ARGuidanceContext(rides: [bessieres(dep: -240)], destinationName: "Lausanne, Ouchy")
                )
            },
            // --loc 46.521334,6.636699
            "ar-last-walk": { app, file in
                show(
                    app,
                    ARScene(picture: picture(file, "010"), heading: 35),
                    ARGuidanceContext(
                        rides: [],
                        destinationName: "Musée Historique",
                        destinationLatitude: 46.52235,
                        destinationLongitude: 6.63790
                    )
                )
            },
            "ar-denied": { app, _ in
                var s = ARScene(picture: UIImage())
                s.denied = true
                show(app, s, nil)
            },
        ]

        private static func bessieres(dep: Double) -> ARGuidanceContext.Ride {
            let now = AppClock.now
            func call(_ lat: Double, _ lon: Double, _ s: Double) -> ARGuidanceContext.Ride.Call {
                .init(
                    latitude: lat,
                    longitude: lon,
                    arrival: now.addingTimeInterval(dep + s)
                )
            }
            return ARGuidanceContext.Ride(
                line: "7",
                destination: "Lausanne, St-François",
                mode: "bus",
                tripID: "T7",
                serviceDate: "2026-12-23",
                boardingStopName: "Lausanne, Bessières",
                boardingStopID: "st:Parentch:1:sloid:89523",
                boardingLatitude: 46.52155,
                boardingLongitude: 6.63730,
                departure: now.addingTimeInterval(dep),
                alightStopName: "Lausanne, Ouchy",
                alightLatitude: 46.5070,
                alightLongitude: 6.6270,
                arrival: now.addingTimeInterval(dep + 900),
                stopsBetween: ["Lausanne, St-François", "Lausanne, Gare"],
                calls: [call(46.5195, 6.6340, 200), call(46.5170, 6.6300, 500), call(46.5070, 6.6270, 900)]
            )
        }

        private static func show(_ app: AppModel, _ scene: ARScene, _ context: ARGuidanceContext?) {
            current = scene
            app.arContext = context
            app.showAR = true
        }

        /// The picture named, that of the bench, or a drawn sign.
        private static func picture(_ file: String, _ id: String) -> UIImage {
            let cache = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "../../../../tools/cache/scan-ocr-bench/images/\(id).jpg").standardizedFileURL.path
            return UIImage(contentsOfFile: file.isEmpty ? cache : file) ?? drawn("Neugut", "12 Bahnhof Stettbach")
        }

        private static func drawn(_ name: String, _ line: String) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1440), format: format).image { c in
                UIColor.systemGray4.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 1080, height: 1440))
                UIColor.systemGray.setFill()
                c.fill(CGRect(x: 0, y: 980, width: 1080, height: 460))
                UIColor.darkGray.setFill()
                c.fill(CGRect(x: 520, y: 300, width: 24, height: 700))
                UIColor.blue.setFill()
                UIBezierPath(roundedRect: CGRect(x: 250, y: 300, width: 580, height: 210), cornerRadius: 14).fill()
                (name as NSString).draw(
                    at: CGPoint(x: 280, y: 318),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: 92), .foregroundColor: UIColor.white]
                )
                (line as NSString).draw(
                    at: CGPoint(x: 284, y: 438),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 44), .foregroundColor: UIColor.white]
                )
            }
        }
    }

    /// A still picture as the camera: shown as the camera would, and handed on ten times a second.
    struct StillCameraView: View {
        let scene: ARScene
        let events: CameraEvents

        var body: some View {
            GeometryReader { geo in
                let size = scene.up.upright(geo.size)
                Image(uiImage: scene.picture).resizable().scaledToFill().frame(width: size.width, height: size.height)
                    .clipped()
                    .rotationEffect(.degrees(scene.up.degrees)).position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .task {
                guard let image = CIImage(image: scene.picture, options: [.applyOrientationProperty: true]) ?? scene
                    .picture.cgImage.map({ CIImage(cgImage: $0) }) else { return }
                events.onState(.live)
                while !Task.isCancelled {
                    events.onFrame(CameraFrame(
                        picture: image,
                        at: AppClock.shared.seconds,
                        pose: CameraPose(heading: scene.heading, pitch: scene.pitch),
                        field: (42, 58),
                        up: scene.up
                    ))
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }
#endif
