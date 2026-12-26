import AVFoundation
import Observation
import SwiftUI

/// The tour's film as it plays: the shots lie one after the other in one file, light or dark, without a sound (docs/tour.md). The first page plays its best one,
/// the page of the guide all of it, and other pages rest on a picture out of it. With Reduce Motion and in Low Power Mode each shot is a picture, for as long as
/// it would play.
@Observable
final class TourFilm {
    /// What the guide says now, and the shot it says it over.
    private(set) var card = TourCard.platform
    private(set) var shot = TourShot.landwasser
    private(set) var isPlaying = false
    /// It has come to its end.
    private(set) var isOver = false
    /// The picture that lies over the film; nil: the film itself is seen.
    private(set) var picture: String?

    @ObservationIgnored let player = AVPlayer()
    /// Pictures instead of the film: nothing is to move, or the film cannot be opened.
    @ObservationIgnored private var isStill: Bool
    @ObservationIgnored private var isDark: Bool
    @ObservationIgnored private var page: TourPage?
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var beat: Any?
    @ObservationIgnored private var watch: NSKeyValueObservation?
    @ObservationIgnored private var stops: NSKeyValueObservation?
    /// On the way to another second of it.
    @ObservationIgnored private var isSeeking = false
    /// The app is in the background.
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private let file: (_ isDark: Bool) -> URL?
    @ObservationIgnored private var stills: Task<Void, Never>?
    @ObservationIgnored private var seeks = 0

    init(isCalm: Bool, isDark: Bool, file: @escaping (_ isDark: Bool) -> URL? = { Bundle.main.url(forResource: $0 ? "tour-dark" : "tour-light", withExtension: "mov") }) {
        self.isDark = isDark
        self.file = file
        isStill = isCalm || ProcessInfo.processInfo.isLowPowerModeEnabled
        guard !isStill else { return }
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .pause
        load()
        beat = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.came(to: t.seconds) }
        }
        stops = player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor [weak self] in self?.pausedByItself() } }
    }

    private func load() {
        guard let file = file(isDark) else { return giveUp() }
        let item = AVPlayerItem(url: file)
        watch = item.observe(\.status) { [weak self] item, _ in
            if item.status == .failed { Task { @MainActor [weak self] in self?.giveUp() } }
        }
        player.replaceCurrentItem(with: item)
    }

    /// The film cannot be opened: its pictures take its place, and what the guide says goes on.
    private func giveUp() {
        guard !isStill else { return }
        let plays = isPlaying
        stop()
        isStill = true
        if !rests, page != nil { go(to: clock, thenPlays: plays) }
    }

    /// The iPhone goes over to the other appearance while the tour is up.
    func wear(isDark now: Bool) {
        guard now != isDark else { return }
        isDark = now
        if let p = picture { picture = p.prefix { $0 != "-" } + (now ? "-dark" : "-light") }
        guard !isStill else { return }
        load()
        // (a page that rests on a picture keeps it)
        if !rests { go(to: clock, thenPlays: isPlaying) }
    }

    // MARK: The pages

    /// The page has a picture out of the film, and does not play it.
    private var rests: Bool { switch page { case .explore, .places, .travel, .location: true; case .hello, .search, .guide, nil: false } }

    /// The seconds of it a page plays.
    private func span(_ p: TourPage?) -> ClosedRange<Double> {
        p == .hello ? TourReel.start(of: .landwasser)...TourReel.end(of: .landwasser) : 0...TourReel.end
    }

    func show(_ to: TourPage) {
        guard to != page else { return }
        page = to
        stop()
        switch to {
        case .hello, .guide:
            begin()
        case .search:
            // (behind the paper: the first moment of what comes next is there when it opens)
            isOver = false
            go(to: 0, thenPlays: false)
        case .explore:
            shot = .stmoritz
            picture = TourStill.name(.stmoritz, isDark: isDark)
        case .places, .travel, .location:
            shot = .zurich
            picture = TourStill.platform(isDark: isDark)
        }
    }

    private func begin() {
        isOver = false
        go(to: span(page).lowerBound, thenPlays: true)
    }

    /// The button on the film: nothing moves that cannot be stopped.
    func toggle() {
        if isPlaying { stop() } else if isOver { begin() } else { play() }
    }

    // MARK: What moves

    private func go(to t: Double, thenPlays plays: Bool) {
        clock = t
        read(t)
        if isStill { if plays { play() }; return }
        if plays { isPlaying = true }
        if player.currentItem?.status == .failed { return giveUp() }
        seeks += 1
        isSeeking = true
        let mine = seeks
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: span(page).upperBound - 1.0 / 60, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.seeks == mine else { return }
                self.isSeeking = false
                if self.player.currentItem?.status == .failed { return self.giveUp() }
                self.picture = nil
                if plays, !self.isAsleep { self.play() }
            }
        }
    }

    /// A call or Siri stopped it: the button says so, and it goes on with that. (Its own end stops it too, before the clock has quite told so.)
    private func pausedByItself() {
        guard !isStill, isPlaying, !isSeeking, !isAsleep, player.timeControlStatus == .paused else { return }
        if player.currentTime().seconds >= span(page).upperBound - 0.1 { came(to: span(page).upperBound) } else { stop() }
    }

    private func play() {
        isPlaying = true
        guard isStill else { return player.play() }
        stills?.cancel()
        stills = Task { [weak self] in
            while let self, !Task.isCancelled, self.isPlaying {
                guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                self.came(to: self.clock + 0.1)
            }
        }
    }

    private func stop() {
        stills?.cancel()
        stills = nil
        seeks += 1
        isSeeking = false
        player.pause()
        if isPlaying { isPlaying = false }
    }

    /// Behind the app's back it stands, and goes on where it was.
    func sleeps(_ now: Bool) {
        guard now != isAsleep else { return }
        isAsleep = now
        guard isPlaying, !isSeeking else { return }
        if !now { play() } else if isStill { stills?.cancel() } else { player.pause() }
    }

    private func came(to t: Double) {
        guard isPlaying, t >= span(page).lowerBound - 0.1 else { return }
        clock = t
        read(min(t, span(page).upperBound - 0.05))
        if t >= span(page).upperBound - 0.05 { stop(); isOver = true }
    }

    private func read(_ t: Double) {
        let s = TourReel.shot(at: t), c = TourReel.card(at: t)
        if shot != s { shot = s }
        if isStill, picture != TourStill.name(s, isDark: isDark) { picture = TourStill.name(s, isDark: isDark) }
        if card != c {
            card = c
            if c == .getOff, page == .guide, isPlaying { Haptics.play(.getOff) }
        }
    }

    func strike() {
        stop()
        if let beat { player.removeTimeObserver(beat) }
        (beat, watch, stops) = (nil, nil, nil)
        player.replaceCurrentItem(with: nil)
    }

    #if DEBUG
    /// A scene: this second of it, and it stands.
    func hold(at t: Double) { stop(); go(to: span(page).lowerBound + t, thenPlays: false) }
    #endif
}

/// The film, all over the screen, with whose land it shows.
struct TourFilmView: View {
    let film: TourFilm
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { g in
            // (a short iPhone does not show all of its height: more goes at the top, sky, than at the foot, or the card would lie over the train)
            let high = max(g.size.height, g.size.width * Self.shape)
            ZStack {
                // (until its first picture is there)
                TourPicture(TourStill.first(isDark: scheme == .dark))
                FilmLayer(player: film.player)
                if let p = film.picture { TourPicture(p).id(p).transition(.opacity) }
            }
            .frame(width: g.size.width, height: high)
            .offset(y: (g.size.height - high) * 0.88)
        }
        .animation(.easeInOut(duration: 0.35), value: film.picture)
        .onChange(of: phase) { _, now in if now != .inactive { film.sleeps(now == .background) } }
        .onChange(of: scheme) { _, now in film.wear(isDark: now == .dark) }
    }
    @Environment(\.colorScheme) private var scheme
    /// Its height for each point of its width.
    private static let shape = 2868.0 / 1320
}

private struct FilmLayer: UIViewRepresentable {
    let player: AVPlayer

    final class Screen: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var film: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Screen {
        let v = Screen()
        (v.film.player, v.film.videoGravity, v.isUserInteractionEnabled) = (player, .resizeAspectFill, false)
        return v
    }
    func updateUIView(_ v: Screen, context: Context) {}
    static func dismantleUIView(_ v: Screen, coordinator: ()) { v.film.player = nil }
}
