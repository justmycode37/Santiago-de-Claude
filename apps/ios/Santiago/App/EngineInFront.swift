import CoreLocation
import SwiftUI

/// The engine in the app is open while the app is in front, and gets ready for the trip that is likely to be asked for next: from here, or to the first
/// place found.
struct EngineInFront: ViewModifier {
    let app: AppModel, search: SearchStore
    @Environment(\.scenePhase) private var scene
    @State private var ends: EngineEnds?
    @State private var last: CLLocation?
    /// "No connection to the server" is on the screen.
    @State private var saysAlone = false
    private var engine: LocalEngine? { app.kante.sides?.local }
    /// Not before the page has what it starts with.
    private static let afterS = 3.0
    /// So far has one to move for other surroundings (metres); on a ride they are others every minute.
    private static let movedM = 300.0, onFootMps = 3.0

    func body(content: Content) -> some View {
        if let engine, let sides = app.kante.sides {
            content
                .overlay(alignment: .top) { ZStack { if saysAlone { alone } }.animation(.smooth, value: saysAlone) }
                .task {
                    for await _ in sides.aloneBegan {
                        saysAlone = true
                        AccessibilityNotification
                            .Announcement(
                                String(localized: "No connection to the server: times by the timetable, without delays")
                            )
                            .post()
                        try? await Task.sleep(for: .seconds(7))
                        saysAlone = false
                    }
                }
                .onChange(of: scene) { mark($1 == .active && engine.state == .open) }
                .task { for await stand in engine.stands { app.engine.is(stand) } }
                // (what had to do without it is asked for now; whatever is on show follows `opened` itself)
                .onChange(of: app.engine.opened) { app.journeys.engineOpened() }
                .task { for await ways in engine.waysNews { app.engine.waysAre(ways) } }
                .onChange(of: app.engine.plansAgain) { app.journeys.engineOpened() }
                .onChange(of: app.engine.asksAgain) { startAgain(engine) }
                .task {
                    var isAsleep = false
                    for await state in engine.states {
                        mark(scene == .active && state == .open)
                        defer { isAsleep = state == .asleep }
                        guard state == .open, !isAsleep else { continue }
                        app.kante.localOpened()
                        last = nil
                        if let here = app.location.location { isNear(here) }
                    }
                }
                .task(id: scene == .background) { await turn(engine, inFront: scene != .background) }
                .onReceive(NotificationCenter.default
                    .publisher(for: UIApplication.didReceiveMemoryWarningNotification))
                { _ in
                    Task { await engine.memoryIsShort() }
                }
                .task { app.location.listen("engine", isNear) }
                .task(id: search.session.results.first?.id) {
                    guard let r = search.session.results.first,
                          (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                    app.kante.prepare(.with {
                        $0
                            .to = .with { $0.pos = Kante_V1_Coord(r.position.coordinate); if let id = r.kanteID,
                                                                                             id
                                                                                                 .hasPrefix("st:")
                                {
                                    $0.id = id
                                }
                            }
                        $0.options = app.settings.settings.planOptions
                    })
                }
        } else { content }
    }

    private var alone: some View {
        Label("No connection to the server: times by the timetable, without delays", systemImage: "wifi.slash")
            .font(.subheadline)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .padding(.horizontal, 16)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { saysAlone = false }
    }

    /// (only what ends it on the screen counts: in the background iOS ends every app at some time, and people do from the app switcher)
    private func mark(_ isOpen: Bool) {
        guard var e = ends, e.isOpen != isOpen else { return }
        e.isOpen = isOpen
        ends = e
        e.write(.standard)
    }

    private func turn(_ engine: LocalEngine, inFront: Bool) async {
        if ends == nil {
            var e = EngineEnds.read(.standard)
            e.started(
                at: Date().timeIntervalSince1970,
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            )
            e.write(.standard)
            ends = e
        }
        guard ends?.isTooOften == false else { return await engine.isInFront(false, leftAlone: inFront) }
        if inFront { await engine.notYet(Self.afterS) }
        if Task.isCancelled { return }
        if !inFront { mark(false) }
        await engine.isInFront(inFront)
    }

    /// "Try again" where it could not be opened, also after it had ended the app too often: that is counted anew.
    private func startAgain(_ engine: LocalEngine) {
        if var e = ends, e.isTooOften {
            (e.times, e.isOpen) = (0, false)
            ends = e
            e.write(.standard)
        }
        Task { await engine.startAgain() }
    }

    private func isNear(_ here: CLLocation) {
        guard here.speed < Self.onFootMps, last.map({ here.distance(from: $0) > Self.movedM }) ?? true,
              engine?.state == .open else { return } // (while it sleeps it does not get ready for them)
        last = here
        app.kante.prepare(.with {
            $0.from = .with { $0.pos = Kante_V1_Coord(here.coordinate) }
            $0.options = app.settings.settings.planOptions
        })
    }
}
