#if DEBUG
    import Observation
    import SwiftUI
    import WidgetKit

    /// Draws the watch's complications and Smart Stack cards inside the watch app at their real Apple HIG dimensions
    /// for 42 mm and 46 mm, in full colour, tinted (`accented` / `vibrant`) and Always On (`isLuminanceReduced`).
    /// Reached via `SANTIAGO_SCENE=faces:<kind>` (`scripts/watch.sh shot faces:trip out.png --size 42`).
    @Observable final class FaceScenes {
        static let shared = FaceScenes()
        private(set) var kind: String?

        static func show(_ kind: String) {
            shared.kind = kind
        }
    }

    struct FaceSceneHost: View {
        private let scenes = FaceScenes.shared

        var body: some View {
            if let kind = scenes.kind {
                FaceSceneCanvas(kind: kind)
                    .ignoresSafeArea()
            }
        }
    }

    /// Real Apple HIG dimensions (pt) for watchOS complications and Smart Stack cards.
    /// Sources: Apple HIG "Widgets" (watchOS Smart Stack dimensions: 42 mm 176×72.5, 46 mm 194×80.5)
    /// and "Complications" (Circular: 44.5 / 50; Corner: 34 / 38).
    private struct FaceMetrics {
        let tag: String
        let rect: CGSize
        let circle: CGFloat
        let corner: CGFloat
        let inlineWidth: CGFloat
        let inlineHeight: CGFloat

        static let mm42 = FaceMetrics(
            tag: "42mm",
            rect: CGSize(width: 176, height: 72.5),
            circle: 44.5,
            corner: 34,
            inlineWidth: 162,
            inlineHeight: 19
        )
        static let mm46 = FaceMetrics(
            tag: "46mm",
            rect: CGSize(width: 194, height: 80.5),
            circle: 50,
            corner: 38,
            inlineWidth: 180,
            inlineHeight: 21
        )

        static func forWidth(_ width: CGFloat) -> FaceMetrics {
            width >= 200 ? .mm46 : .mm42
        }
    }

    private enum FaceLook {
        case full, accented, vibrant, dimmed

        var tag: String {
            switch self {
            case .full: "full"
            case .accented: "tinted"
            case .vibrant: "vibrant"
            case .dimmed: "dim"
            }
        }

        var renderingMode: WidgetRenderingMode {
            switch self {
            case .full, .dimmed: .fullColor
            case .accented: .accented
            case .vibrant: .vibrant
            }
        }

        var isDimmed: Bool { self == .dimmed }
    }

    private struct FaceSceneCanvas: View {
        let kind: String

        var body: some View {
            GeometryReader { geo in
                let parts = kind.split(separator: "-").map(String.init)
                let base = parts.first ?? "trip"
                let flags = Set(parts.dropFirst())
                let look: FaceLook = flags.contains("dim") ? .dimmed
                    : flags.contains("vibrant") ? .vibrant
                    : flags.contains("tinted") ? .accented
                    : .full
                let metrics = FaceMetrics.forWidth(geo.size.width)
                let words = FaceWords.forCurrentLanguage()
                let now = Date.now

                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 5) {
                        Text(verbatim: "\(metrics.tag) \(kind)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 14)
                            .padding(.top, 9)

                        switch base {
                        case "trip":
                            tripScene(flags: flags, look: look, metrics: metrics, words: words, now: now)
                        case "board":
                            boardScene(flags: flags, look: look, metrics: metrics, words: words, now: now)
                        case "places":
                            placesScene(flags: flags, look: look, metrics: metrics, words: words, now: now)
                        case "controls":
                            controlsScene(words: words, metrics: metrics)
                        default:
                            tripScene(flags: flags, look: look, metrics: metrics, words: words, now: now)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .widgetInk(at: now)
                .environment(\.widgetRenderingMode, look.renderingMode)
                .environment(\.isLuminanceReduced, look.isDimmed)
                .environment(\.colorScheme, .dark)
            }
        }

        // MARK: Next trip scenes

        @ViewBuilder
        private func tripScene(
            flags: Set<String>,
            look: FaceLook,
            metrics: FaceMetrics,
            words: OutsideWords,
            now: Date
        ) -> some View {
            let t = now.timeIntervalSince1970
            if flags.contains("empty") {
                let empty = trip([], words, t)
                let cancelled: TripShown = {
                    var j = OutsideJourney.sample(now: t, ahead: 14 * 60)
                    j.rides[1].trouble = .cancelled
                    return trip([j], words, t)
                }()
                VStack(spacing: 4) {
                    rectTile(metrics, look: look) { WatchTripRectangle(shown: cancelled) }
                    rectTile(metrics, look: look) { WatchTripRectangle(shown: empty) }
                    HStack(spacing: 12) {
                        circleTile(metrics, look: look) { WatchTripCircle(shown: cancelled) }
                        circleTile(metrics, look: look) { WatchTripCircle(shown: empty) }
                        circleTile(metrics, look: look) {
                            WatchTripCircle(shown: trip([.sample(now: t)], words, t))
                                .redacted(reason: .placeholder)
                        }
                    }
                }
            } else {
                let shown: TripShown = {
                    if flags.contains("way") {
                        // On board / changing with platform change and delay.
                        var j = OutsideJourney.sample(now: t, ahead: -30 * 60)
                        j.rides[1].late = 3
                        j.rides[1].planned = "5"
                        return trip([j], words, t)
                    }
                    if flags.contains("old") {
                        var j = OutsideJourney.sample(now: t, ahead: 18 * 60)
                        j.rides[0].ask = "sample"
                        j.asOf = t - 2400
                        return trip([j], words, t)
                    }
                    if flags.contains("off") {
                        // Followed: time to get off.
                        var j = OutsideJourney.sample(now: t, ahead: 0, id: OutsideJourney.followed)
                        let past = j.rides[0].arr - t - 60
                        for i in j.rides.indices {
                            j.rides[i].dep -= past
                            j.rides[i].arr -= past
                        }
                        return trip([j], words, t)
                    }
                    if flags.contains("day") {
                        var j = OutsideJourney.sample(now: t, ahead: 50 * 3600)
                        j.day = OutsideClock.day(Date(timeIntervalSince1970: j.leave))
                        return trip([j], words, t)
                    }
                    return trip([.sample(now: t, ahead: 24 * 60)], words, t)
                }()
                let cornerLabel = WatchFaceLabels.tripCorner(
                    now: shown.now,
                    stop: shown.stop,
                    says: shown.says,
                    isRightToLeft: shown.isRightToLeft,
                    isOld: shown.isOld
                )
                fourFamilies(
                    metrics: metrics,
                    look: look,
                    inline: { WatchTripLine(shown: shown) },
                    rect: { WatchTripRectangle(shown: shown) },
                    circle: { WatchTripCircle(shown: shown) },
                    corner: { WatchTripCorner(shown: shown).cornerContent },
                    cornerLabel: cornerLabel
                )
            }
        }

        private func trip(_ all: [OutsideJourney], _ words: OutsideWords, _ now: Double) -> TripShown {
            TripShown(WatchFaceTrips(all, now: now), WatchTexts(words: words), now: now)
        }

        // MARK: Departures scenes

        @ViewBuilder
        private func boardScene(
            flags: Set<String>,
            look: FaceLook,
            metrics: FaceMetrics,
            words: OutsideWords,
            now: Date
        ) -> some View {
            if flags.contains("old") {
                let offline = BoardShown.sample(now: now, words: words, isOffline: true)
                let noStop = BoardShown(stop: nil, board: nil, words: words, now: now)
                VStack(spacing: 4) {
                    rectTile(metrics, look: look) { WatchBoardRectangle(shown: offline) }
                    rectTile(metrics, look: look) { WatchBoardRectangle(shown: noStop) }
                    HStack(spacing: 14) {
                        circleTile(metrics, look: look) { WatchBoardCircle(shown: offline) }
                        circleTile(metrics, look: look) { WatchBoardCircle(shown: noStop) }
                    }
                }
            } else {
                let shown = BoardShown.sample(now: now, words: words)
                let cornerLabel = WatchFaceLabels.boardCorner(
                    first: shown.first,
                    fallback: shown.rows.first,
                    stopName: shown.name,
                    words: shown.words,
                    isRightToLeft: shown.isRightToLeft
                )
                fourFamilies(
                    metrics: metrics,
                    look: look,
                    inline: { WatchBoardLine(shown: shown) },
                    rect: { WatchBoardRectangle(shown: shown) },
                    circle: { WatchBoardCircle(shown: shown) },
                    corner: { WatchBoardCorner(shown: shown).cornerContent },
                    cornerLabel: cornerLabel
                )
            }
        }

        // MARK: Saved places scenes

        @ViewBuilder
        private func placesScene(
            flags: Set<String>,
            look: FaceLook,
            metrics: FaceMetrics,
            words: OutsideWords,
            now: Date
        ) -> some View {
            if flags.contains("empty") {
                let t = now.timeIntervalSince1970
                let walkPlace: PlaceShown = {
                    var p = PlaceShown(OutsidePlace(
                        id: OutsidePlace.home,
                        role: .home,
                        title: words.home,
                        detail: "",
                        symbol: AppSymbol.house
                    ))
                    p.way = OutsideWay(leave: t, arrive: t + 11 * 60)
                    p.asOf = OutsideWords.fill(words.asOf, OutsideClock.hm(now.addingTimeInterval(-600)))
                    return p
                }()
                let unset = PlaceShown(
                    OutsidePlace(
                        id: OutsidePlace.work,
                        role: .work,
                        title: words.work,
                        detail: words.set,
                        symbol: "briefcase"
                    ),
                    isSet: false
                )
                VStack(spacing: 4) {
                    rectTile(metrics, look: look) { WatchPlaceRectangle(place: walkPlace, words: words) }
                    rectTile(metrics, look: look) { WatchPlaceRectangle(place: unset, words: words) }
                    HStack(spacing: 14) {
                        circleTile(metrics, look: look) { WatchPlaceCircle(place: walkPlace, words: words) }
                        circleTile(metrics, look: look) { WatchPlaceCircle(place: unset, words: words) }
                    }
                }
            } else {
                let place = PlaceShown.sample(words, now: now)[0]
                let cornerLabel = WatchFaceLabels.placeCorner(
                    title: place.title,
                    way: place.way,
                    words: words,
                    isRightToLeft: false
                )
                fourFamilies(
                    metrics: metrics,
                    look: look,
                    inline: { WatchPlaceLine(place: place, words: words) },
                    rect: { WatchPlaceRectangle(place: place, words: words) },
                    circle: { WatchPlaceCircle(place: place, words: words) },
                    corner: { WatchPlaceCorner(place: place, words: words).cornerContent },
                    cornerLabel: cornerLabel
                )
            }
        }

        // MARK: Controls preview

        private func controlsScene(words: OutsideWords, metrics: FaceMetrics) -> some View {
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    controlPill(symbol: AppSymbol.house, title: words.tripHome)
                    controlPill(symbol: "tram", title: words.near)
                }
                Text(verbatim: "Control Center, Smart Stack, Action")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.small)
                    .multilineTextAlignment(.center)
                    .frame(width: metrics.rect.width)
            }
            .padding(.top, 16)
        }

        private func controlPill(symbol: String, title: String) -> some View {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.14)).frame(width: 54, height: 54)
                    Image(symbol: symbol)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Palette.accent)
                }
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(width: 76)
            }
        }

        // MARK: 4-family layout at exact HIG sizes

        @ViewBuilder
        private func fourFamilies<I: View, R: View, C: View, K: View>(
            metrics: FaceMetrics,
            look: FaceLook,
            @ViewBuilder inline: () -> I,
            @ViewBuilder rect: () -> R,
            @ViewBuilder circle: () -> C,
            @ViewBuilder corner: () -> K,
            cornerLabel: String
        ) -> some View {
            VStack(spacing: 7) {
                inline()
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(look == .dimmed ? Color.white.opacity(0.7) : Color.white)
                    .frame(width: metrics.inlineWidth, height: metrics.inlineHeight, alignment: .leading)

                rectTile(metrics, look: look) { rect() }

                HStack(spacing: 12) {
                    circleTile(metrics, look: look) { circle() }
                    cornerTile(metrics, look: look, label: cornerLabel) { corner() }
                }
            }
        }

        private func rectTile<Content: View>(
            _ metrics: FaceMetrics,
            look: FaceLook,
            @ViewBuilder content: () -> Content
        ) -> some View {
            content()
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(width: metrics.rect.width, height: metrics.rect.height, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(look == .dimmed ? Color.black : Color(hex: 0x161618))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(look == .dimmed ? 0.16 : 0.12), lineWidth: 0.75)
                        }
                }
                .clipped()
        }

        private func circleTile<Content: View>(
            _ metrics: FaceMetrics,
            look: FaceLook,
            @ViewBuilder content: () -> Content
        ) -> some View {
            ZStack {
                Circle()
                    .fill(look == .dimmed ? Color.black : Color.white.opacity(0.14))
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(look == .dimmed ? 0.22 : 0.12), lineWidth: 0.75)
                    }
                content()
            }
            .frame(width: metrics.circle, height: metrics.circle)
            .clipShape(Circle())
        }

        /// Shows the corner complication's inner view in its real HIG slot beside a curved bezel preview of `widgetLabel`.
        private func cornerTile<Content: View>(
            _ metrics: FaceMetrics,
            look: FaceLook,
            label: String,
            @ViewBuilder content: () -> Content
        ) -> some View {
            HStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(look == .dimmed ? Color.black : Color.white.opacity(0.12))
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(look == .dimmed ? 0.22 : 0.12), lineWidth: 0.75)
                        }
                    content()
                }
                .frame(width: metrics.corner, height: metrics.corner)
                .clipShape(Circle())

                CurvedBezelPreview(
                    text: label,
                    color: look == .full ? Palette.accentInk : Color.white.opacity(look == .dimmed ? 0.65 : 0.85)
                )
                .frame(width: metrics.rect.width - metrics.circle - metrics.corner - 28, height: metrics.circle)
            }
        }
    }

    /// Gentle curved text preview standing in for the watch face's curved `widgetLabel` slot in screenshots.
    private struct CurvedBezelPreview: View {
        let text: String
        let color: Color

        var body: some View {
            let shown = text.count > 22 ? String(text.prefix(21)) + "…" : text
            let chars = Array(shown)
            let mid = Double(max(1, chars.count - 1)) / 2
            HStack(spacing: 0.2) {
                ForEach(Array(chars.enumerated()), id: \.offset) { i, ch in
                    let norm = (Double(i) - mid) / max(1, mid)
                    Text(verbatim: String(ch))
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(color)
                        .rotationEffect(.degrees(norm * 12))
                        .offset(y: abs(norm) * abs(norm) * 4)
                }
            }
            .padding(.vertical, 4)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    /// Lets `--lang de` and `--lang fr` shots test real German and French words before the string catalog script runs.
    private enum FaceWords {
        static func forCurrentLanguage() -> OutsideWords {
            let code = Locale.preferredLanguages.first?.prefix(2).lowercased() ?? "en"
            switch code {
            case "de":
                return OutsideWords(
                    departures: "Abfahrten", cancelled: "Fällt aus",
                    noDepartures: "Keine Abfahrten in den nächsten Stunden.",
                    failed: "Abfahrten konnten nicht geladen werden.",
                    unknown: "Santiago hat keine Abfahrten für diese Haltestelle.",
                    noStop: "Öffnen Sie die Abfahrten einer Haltestelle in Santiago. Sie erscheinen dann hier.",
                    ranOut: "Tippen für neue Abfahrten.", offline: "Keine Verbindung",
                    platform: "Gleis", bay: "Kante", pier: "Steg",
                    train: "Zug", tram: "Tram", bus: "Bus", boat: "Schiff", cable: "Seilbahn",
                    home: "Zuhause", work: "Arbeit", set: "Festlegen",
                    search: "Suchen", tripHome: "Fahrt nach Hause", near: "Abfahrten in Ihrer Nähe",
                    nothingSaved: "Markieren Sie einen Ort in Santiago mit Stern.",
                    plans: "Plant den Weg dorthin", refresh: "Neue Abfahrten", gone: "Nicht mehr gespeichert",
                    asOf: "Stand %@", offlineAsOf: "Keine Verbindung · Stand %@",
                    late: "%@ min Verspätung", instead: "nicht %@", to: "nach %@",
                    walk: "Gehen", getOn: "Einsteigen", getOff: "Aussteigen", change: "Umsteigen",
                    then: "Dann", minutes: "min", leaveIn: "Losgehen in", leaveAt: "Losgehen um",
                    leavesIn: "Abfahrt in", leavesAt: "Abfahrt um", arrival: "Ankunft", tomorrow: "Morgen",
                    noJourney: "Speichern Sie eine Fahrt in Santiago. Sie erscheint dann hier.",
                    leaves: "Abfahrt %@", isOff: "%@ fällt aus",
                    skips: "%@ hält nicht mehr in %2", noTime: "Zu wenig Zeit zum Umsteigen in %@"
                )
            case "fr":
                return OutsideWords(
                    departures: "Départs", cancelled: "Supprimé",
                    noDepartures: "Aucun départ dans les prochaines heures.",
                    failed: "Les départs n’ont pas pu être chargés.",
                    unknown: "Santiago n’a pas de départs pour cet arrêt.",
                    noStop: "Ouvrez les départs d’un arrêt dans Santiago. Ils s’affichent ensuite ici.",
                    ranOut: "Touchez pour de nouveaux départs.", offline: "Pas de connexion",
                    platform: "Voie", bay: "Quai", pier: "Débarcadère",
                    train: "Train", tram: "Tram", bus: "Bus", boat: "Bateau", cable: "Téléphérique",
                    home: "Domicile", work: "Travail", set: "Définir",
                    search: "Rechercher", tripHome: "Trajet domicile", near: "Départs près de vous",
                    nothingSaved: "Ajoutez une étoile à un lieu dans Santiago.",
                    plans: "Planifie le trajet", refresh: "Nouveaux départs", gone: "N’est plus enregistré",
                    asOf: "État à %@", offlineAsOf: "Pas de connexion · état à %@",
                    late: "%@ min de retard", instead: "pas %@", to: "vers %@",
                    walk: "Marcher", getOn: "Monter", getOff: "Descendre", change: "Changer",
                    then: "Puis", minutes: "min", leaveIn: "Partir dans", leaveAt: "Partir à",
                    leavesIn: "Départ dans", leavesAt: "Départ à", arrival: "Arrivée", tomorrow: "Demain",
                    noJourney: "Enregistrez un trajet dans Santiago. Il s’affiche ensuite ici.",
                    leaves: "Départ %@", isOff: "%@ est supprimé",
                    skips: "%@ ne s’arrête plus à %2", noTime: "Pas assez de temps pour changer à %@"
                )
            default:
                return .own
            }
        }
    }
#endif
