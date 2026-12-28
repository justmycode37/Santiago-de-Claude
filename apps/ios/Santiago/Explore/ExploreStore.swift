import Foundation
import Observation

/// "Good for today" and "For the weekend" at work: chooses (`ExploreQuestion`), asks how long it takes to what is shown, and chooses again where that
/// turns out too long. What has been shown stays for the day. Once hardly anything is left for today, tomorrow comes with it.
@Observable
final class ExploreStore {
    /// When to leave for a suggestion from a point, and how long it takes. Throws while nobody can say.
    typealias Ask = (_ to: Suggestion, _ from: SportPoint, _ at: JourneyTimeQuery) async throws -> ExploreTravel

    /// What the choice depends on besides the time.
    struct Circumstances {
        var here: SportPoint
        /// The traveller's own position; else the middle of the map.
        var isPosition: Bool
        var kinds: Set<Suggestion.Kind>
        var isBarrierFree: Bool
        /// The kinds chosen in "Events for you".
        var tags: Set<String> = []
        var events: [CommunityEvent]
        /// What journeys are planned with, in a word: other settings, other times.
        var options = 0
        /// The day trips that have a photo for that day, as far as one knows by now; nil: that does not matter.
        var pictured: ((Date) -> Set<String>)?
        /// Everything that has a photo of its very own on that day; nil: that does not matter.
        var own: ((Date) -> Set<String>)?
    }

    private(set) var data = ExploreData()
    /// Today's that have a photo.
    private(set) var today: [Suggestion] = []
    /// What the cover shows: of today's, and where hardly anything is left, tomorrow's after it, all with a photo. Where that is a single one, one without a photo behind it.
    /// (With four photos there is a guest only while one looks at it, see `reviewGuest`: the fourth photo waits.)
    var cover: [Suggestion] {
        let list = withPhoto
        guard !list.isEmpty, let plain = below.first(where: { $0.id == guest }), Self.isPromised(plain),
              !list.contains(where: { $0.id == plain.id }) else { return list }
        return list.prefix(ExploreQuestion.most - 1) + [plain]
    }
    private var withPhoto: [Suggestion] {
        guard ofToday.count <= Self.fewToday else { return ofToday }
        return ofToday + ofTomorrow.filter { s in !ofToday.contains { $0.id == s.id } }
            .prefix(ExploreQuestion.most - ofToday.count)
    }
    /// What is not on the cover, further down: a row of them, those with a photo first.
    var more: [Suggestion] {
        let above = Set(cover.map(\.id))
        return below.filter { !above.contains($0.id) }
    }
    private var ofToday: [Suggestion] = []
    private var ofTomorrow: [Suggestion] = []
    /// With a photo too, but not on the cover.
    private var moreToday: [Suggestion] = []
    private var moreTomorrow: [Suggestion] = []
    private var plainToday: [Suggestion] = []
    private var plainTomorrow: [Suggestion] = []
    private var below: [Suggestion] {
        var seen = Set<String>()
        return (moreToday + moreTomorrow + plainToday + plainTomorrow).filter { seen.insert($0.id).inserted }
    }
    /// The one without a photo that is on the cover.
    private var guest: String?
    /// Why the cover shows none once the choice is made: neither today nor tomorrow has anything (or nobody can say how to get there tomorrow), or nothing has a photo.
    enum Lack { case ideas, photos }
    private(set) var lack: Lack?
    /// It is known that today has nothing any more: what there is, or is still being asked about, is tomorrow's.
    private(set) var isTodayOver = false
    /// The card of the cover that one looks at; nil: the first.
    @ObservationIgnored var inFront: String?
    /// The weekend to come, what is left of it, without the day on the cover and the places further up; on a Sunday afternoon, tomorrow.
    var later: [Suggestion] {
        let above = Set((cover + below).map(\.id))
        return laterDays.flatMap { byDay[Self.key($0)] ?? [] }.filter { !above.contains($0.id) }
    }
    var isLaterWeekend: Bool { laterDays.contains { [1, 7].contains(SwissTime.calendar.component(.weekday, from: $0)) }
    }
    private var laterDays: [Date] = []
    private var byDay: [String: [Suggestion]] = [:]
    private(set) var isReady = false
    /// Nobody could be asked how long it takes.
    private(set) var isUnanswered = false
    /// "Near" is near the middle of the map.
    private(set) var isAroundMap = false

    /// Questions to the engine each time the page is looked at.
    static let mostAsks = 14
    /// So many of them today's leave for the days to come.
    static let asksForLater = 4
    /// How long an answer holds (s); one for which to leave soon, and that one once one has moved so far (m).
    static let holds = 3600.0, soonHolds = 240.0, movedHolds = 60.0, movedM = 100.0
    /// Nearer than this (m) and sooner than that (s) one is still at the same place: no new questions on every step or in a train.
    static let sameM = 300.0, sameS = 300.0
    /// Nearer than this (km) there is a way for sure.
    static let besideKm = 1.0
    /// Further away than this (m) the day's choice is made anew.
    static let elsewhereM = 5000.0
    /// So many for a day of the weekend, and for the only one that is left.
    static let ofADay = 2, ofTheOnlyDay = 3
    /// So many ski areas are asked about their lifts in an hour, and not before this hour: until then few are open, and that says nothing about the day.
    static let mostAreas = 4, liftHour = 9
    /// On a Sunday with fewer than this and later than that, tomorrow's are shown.
    static let few = 3, lateHour = 14
    /// With so many left for today or fewer, the cover goes on with tomorrow.
    static let fewToday = 1
    /// So many further down, and with fewer than so many with a photo on the cover, one from there is on it.
    static let row = 3, fewPhotos = 2
    /// So long (s) without a new choice one was not looking: then it is decided again which has a photo.
    static let awayS = 300.0

    /// `from`: where one was.
    private struct Answer {
        var travel: ExploreTravel?
        var at: Date
        var from: SportPoint
        /// It would take away a row of the days to come that can be read: that one stays as it is while the page is in front.
        var isLate = false
    }
    private struct Lifts { var open: Int?; var at: Date }
    /// How many questions are left this time; none any more once a whole round had no answer.
    private struct Asks {
        var left: Int, isClosed = false
        /// Rounds without an answer that ended nothing, as what they asked about fails each time.
        var spared = 0
    }
    /// By day and suggestion.
    @ObservationIgnored private var answers: [String: Answer] = [:]
    @ObservationIgnored private var lifts: [String: Lifts] = [:]
    /// What is chosen for a day by itself: the cover (and a day to come), what has a photo further down, what has none.
    private struct Slot: Hashable {
        enum Part { case cover, more, plain }
        var day: String, part: Part
    }
    @ObservationIgnored private var kept: [Slot: [String]] = [:]
    /// Whether it had a photo when it was put on show, by day and suggestion: a photo that fails or comes later moves no card one may be looking at.
    @ObservationIgnored private var hadPhoto: [String: Bool] = [:]
    @ObservationIgnored private var chosenAt: Date?
    @ObservationIgnored private var place: (at: SportPoint, since: Date, isPosition: Bool)?
    /// The last one that had no answer.
    @ObservationIgnored private var failedLast: String?
    /// How many times in a row nobody could answer, by suggestion.
    @ObservationIgnored private var failures: [String: Int] = [:]
    /// Where the day's choice was made.
    @ObservationIgnored private var home: SportPoint?
    @ObservationIgnored private var options = 0
    /// The day the choice is for.
    @ObservationIgnored private var chosenOn: String?
    @ObservationIgnored private var hasData = false
    /// The rows that can be read since the page came to the front, by day.
    @ObservationIgnored private var front: [String: Set<String>] = [:]
    private let read: () async -> ExploreData
    /// So long a row waits in grey for its answer; then it can be read and tapped without.
    @ObservationIgnored var patience: Duration
    /// Lets that time pass; a test says itself when it is over.
    @ObservationIgnored var wait: (ContinuousClock.Instant) async -> Void = { try? await Task.sleep(until: $0) }

    init(
        patience: Duration = .seconds(4),
        read: @escaping () async -> ExploreData = { await ExploreData.bundled.value }
    ) {
        (self.patience, self.read) = (patience, read)
    }

    /// The page is no longer in front: what turned out to have no way there may go, and nobody comes back to cards for tomorrow that were still being asked about.
    func leave() {
        front = [:]
        // (the card that was opened stays: its photo shrinks back into it)
        let looked = cover.first { $0.id == inFront } ?? cover.first
        keepPromised(and: looked?.isAsked == false ? looked?.id : nil)
        for key in answers.keys { answers[key]?.isLate = false }
    }

    /// The lists' data, without a suggestion.
    func load() async {
        guard !hasData else { return }
        let all = await read()
        guard !hasData else { return }
        (data, hasData) = (all, true)
    }

    /// On another day than the last choice its "today" is yesterday, and goes. What was tomorrow's is today's then, until the day begins: later, some
    /// of it may be over. What one had to leave for already is not promised.
    func turnDay(_ now: Date) {
        let day = Self.key(now)
        defer { chosenOn = day }
        guard let chosenOn, chosenOn != day else { return }
        func turned(_ list: [Suggestion]) -> [Suggestion] {
            list
                .filter { s in
                    s.travel?.minutes != nil && s.travel?.isGone(now) == false && s.day
                        .map { Self.key($0) == day && now < $0 } == true
                }.map { s in
                    var s = s
                    s.day = nil
                    return s
                }
        }
        (ofToday, moreToday, plainToday) = (turned(ofTomorrow), turned(moreTomorrow), turned(plainTomorrow))
        (ofTomorrow, moreTomorrow, plainTomorrow) = ([], [], [])
        (today, isReady, isTodayOver) = (ofToday, !(ofToday + below).isEmpty, false)
        lack = ofToday.isEmpty && !below.isEmpty ? .photos : nil
        reviewGuest(invites: true)
        hadPhoto = hadPhoto.filter { $0.key.hasPrefix(day + "|") }
        failures = [:]
        laterDays.removeAll { $0 < now || Self.key($0) == day }
        let days = Set(laterDays.map { Self.key($0) })
        byDay = byDay.filter { days.contains($0.key) }
        // (and it stays the day's choice)
        front = front.filter { days.contains($0.key) || $0.key == day }
        kept = kept.filter { days.contains($0.key.day) || $0.key.day == day }
        if !cover.contains(where: { $0.id == inFront }) { inFront = nil }
    }

    /// Chooses for this moment. Cancelled with the task it runs in: what was known by then stays.
    /// - Parameter openLifts: how many lifts of a ski area are open, where somebody says so.
    func update(_ c: Circumstances, now: Date, openLifts: ((String) async -> Int?)? = nil, ask: @escaping Ask) async {
        await load()
        guard !Task.isCancelled else { return }
        turnDay(now)
        settle(c, now)
        if let chosenAt, abs(now.timeIntervalSince(chosenAt)) > Self.awayS { hadPhoto = [:] }
        chosenAt = now
        var asks = Asks(left: Self.mostAsks - Self.asksForLater)
        // (before seven, as of seven)
        let start = max(now, Self.clock(7, now))
        let leaving = start > now ? start : nil, photos = pictured(c, start)
        let list = await fill(
            c,
            start,
            asked: now,
            leaving: leaving,
            count: ExploreQuestion.most,
            without: [],
            beside: [],
            pictured: photos,
            isCover: true,
            &asks,
            openLifts,
            ask
        ) { list in
            (self.today, self.ofToday) = (
                list,
                Self.cover(
                    list,
                    before: self.ofToday.map(\.id),
                    inFront: self.inFront,
                    readable: self.front[Self.key(start)] ?? []
                )
            )
            self.remember(self.ofToday, start, hasPhoto: true)
            self.reviewGuest()
        }
        guard let list else { return }
        var seen = Set(list.map(\.id)), beside = Self.places(list), kinds: Set<Suggestion.Kind> = []
        func add(_ found: [Suggestion]) {
            seen.formUnion(found.map(\.id))
            beside += Self.places(found)
        }
        if photos != nil {
            var next: [Suggestion] = []
            // (a cover that has too few itself gets none taken away by what is below it)
            if list.count >= Self.fewPhotos {
                let found = await fill(
                    c,
                    start,
                    asked: now,
                    leaving: leaving,
                    count: max(0, Self.row - standing(plainToday, start)),
                    without: seen,
                    beside: beside,
                    pictured: photos,
                    part: .more,
                    &asks,
                    nil,
                    ask
                ) { found in
                    self.moreToday = found
                    self.remember(found, start, hasPhoto: true)
                    self.reviewGuest()
                }
                guard let found else { return }
                next = found
            }
            if moreToday != next { moreToday = next }
            add(next)
            let plain = await fill(
                c,
                start,
                asked: now,
                leaving: leaving,
                count: list.count < Self.fewPhotos ? ExploreQuestion.most : Self.row - next.count,
                without: seen,
                beside: beside,
                pictured: photos,
                part: .plain,
                &asks,
                nil,
                ask
            ) { found in
                self.plainToday = found
                self.remember(found, start, hasPhoto: false)
                self.reviewGuest()
            }
            guard let plain else { return }
            add(plain)
        } else if !(moreToday + plainToday).isEmpty {
            (moreToday, plainToday) = ([], [])
        }
        if !asks.isClosed { asks.left += Self.asksForLater }
        // (one that nobody has said the way to yet is not on the cover, and still something for today; no longer once that has failed twice)
        let open = list
            .filter { s in isOpen(s, start) && failures[s.id, default: 0] < 2 && !ofToday.contains { $0.id == s.id } }
            .count
        let tomorrow = Self.morning(1, now), left = ofToday.count + moreToday.count + plainToday.count + open,
            isLittle = left <= Self.fewToday
        var isAsking = false
        if isTodayOver != (left == 0) { isTodayOver = left == 0 }
        if isLittle {
            // (while nobody answers, no card comes for each new try only to go again)
            func shown(_ found: [Suggestion]) -> [Suggestion] {
                Self.on(
                    tomorrow,
                    isUnanswered ? found.filter { $0.travel?.minutes != nil } : found
                )
            }
            let photos = pictured(c, tomorrow)
            let found = await fill(
                c,
                tomorrow,
                asked: now,
                leaving: tomorrow,
                count: ExploreQuestion.most - ofToday.count,
                without: seen,
                beside: beside,
                pictured: photos,
                isCover: true,
                &asks,
                nil,
                ask
            ) { found in
                self.ofTomorrow = Self.cover(
                    shown(found),
                    before: self.ofTomorrow.map(\.id),
                    inFront: self.inFront,
                    readable: self.front[Self.key(tomorrow)] ?? []
                )
                self.remember(self.ofTomorrow, tomorrow, hasPhoto: true)
                self.reviewGuest()
            }
            guard let found else { return }
            isAsking = found.contains { isOpen($0, tomorrow) }
            keepPromised()
            add(ofTomorrow)
            if photos != nil {
                let isFew = withPhoto.count < Self.fewPhotos, room = Self.row - moreToday.count - plainToday.count
                if isFew {
                    if !moreTomorrow.isEmpty { moreTomorrow = [] }
                } else {
                    let next = await fill(
                        c,
                        tomorrow,
                        asked: now,
                        leaving: tomorrow,
                        count: max(0, room - standing(plainTomorrow, tomorrow)),
                        without: seen,
                        beside: beside,
                        pictured: photos,
                        part: .more,
                        &asks,
                        nil,
                        ask
                    ) { found in
                        self.moreTomorrow = shown(found)
                        self.remember(self.moreTomorrow, tomorrow, hasPhoto: true)
                        self.reviewGuest()
                    }
                    guard let next else { return }
                    isAsking = isAsking || next.contains { isOpen($0, tomorrow) }
                    keepPromised()
                    add(moreTomorrow)
                }
                let plain = await fill(
                    c,
                    tomorrow,
                    asked: now,
                    leaving: tomorrow,
                    count: max(0, isFew ? ExploreQuestion.most - plainToday.count : room - moreTomorrow.count),
                    without: seen,
                    beside: beside,
                    pictured: photos,
                    part: .plain,
                    &asks,
                    nil,
                    ask
                ) { found in
                    self.plainTomorrow = shown(found)
                    self.remember(self.plainTomorrow, tomorrow, hasPhoto: false)
                    self.reviewGuest()
                }
                guard let plain else { return }
                isAsking = isAsking || plain.contains { isOpen($0, tomorrow) }
                keepPromised()
                add(plainTomorrow)
            }
        }
        if !isLittle, !ofTomorrow.isEmpty { ofTomorrow = [] }
        if !isLittle || photos == nil,
           !(moreTomorrow + plainTomorrow).isEmpty { (moreTomorrow, plainTomorrow) = ([], []) }
        reviewGuest(invites: true)
        // (where the questions did not suffice, nobody says that there is nothing: they are asked the next time)
        lack = !cover.isEmpty ? nil : !more.isEmpty ? .photos : isAsking && !isUnanswered ? nil : .ideas
        var days = Self.weekend(after: now)
        if !(ofTomorrow + moreTomorrow + plainTomorrow).isEmpty {
            // (Sunday after a Saturday on the cover: other kinds first)
            if let i = days.firstIndex(of: tomorrow) { days.remove(at: i); kinds = Set(ofTomorrow.map(\.kind)) }
        } else if days.isEmpty, ofToday.count + moreToday.count + plainToday.count < Self.few, now >= Self.clock(
            Self.lateHour,
            now
        ) {
            days = [tomorrow]
        }
        laterDays = days
        for day in days {
            // (whether lifts are open is said for today only)
            let more = await fill(
                c,
                day,
                asked: now,
                leaving: day,
                count: days.count > 1 ? Self.ofADay : Self.ofTheOnlyDay,
                without: seen,
                beside: beside,
                last: kinds,
                &asks,
                nil,
                ask
            ) { found in
                self.byDay[Self.key(day)] = Self.on(day, found)
            }
            guard let more else { return }
            add(more)
            kinds = Set(more.map(\.kind))
        }
    }

    /// With a single photo on the cover, one without comes behind it, never before it and never alone, and only with a time. It goes as soon as it is not
    /// needed any more, unless one looks at it just then. One is invited only when the choice is made: until then a photo may still come.
    private func reviewGuest(invites: Bool = false) {
        let photos = withPhoto, isSingle = !photos.isEmpty && photos.count < Self.fewPhotos,
            can = below.filter { s in Self.isPromised(s) && !photos.contains { $0.id == s.id } }
        let next: String? = if let guest, can.contains(where: { $0.id == guest }),
                               isSingle || (inFront == guest && !photos.isEmpty) { guest }
        else if invites, isSingle { can.first?.id } else { nil }
        if next != guest { guest = next }
    }

    private static func isPromised(_ s: Suggestion) -> Bool {
        !s.isAsked && s.travel?.minutes != nil
    }

    /// "29 km away" is nothing to look forward to in the evening.
    private func keepPromised(and opened: String? = nil) {
        func stays(_ s: Suggestion) -> Bool {
            Self.isPromised(s) || s.id == opened
        }
        if !ofTomorrow.allSatisfy(stays) { ofTomorrow = ofTomorrow.filter(stays) }
        if !moreTomorrow.allSatisfy(stays) { moreTomorrow = moreTomorrow.filter(stays) }
        if !plainTomorrow.allSatisfy(stays) { plainTomorrow = plainTomorrow.filter(stays) }
    }

    /// Nobody has been asked yet how long it takes, or nobody could answer.
    private func isOpen(_ s: Suggestion,
                        _ day: Date) -> Bool
    {
        s.travel == nil && answers["\(Self.key(day))|\(s.id)"] == nil
    }

    /// Beside these no other day trip is suggested: a castle, and the museum in it.
    private static func places(_ list: [Suggestion]) -> [SportPoint] {
        list.filter { $0.kind == .trip }.map(\.at)
    }

    /// The day trips with a photo for that day; what is on show already stays what it was.
    private func pictured(_ c: Circumstances, _ day: Date) -> Set<String>? {
        guard var ids = c.pictured?(day) else { return nil }
        let day = Self.key(day) + "|"
        for (key, has) in hadPhoto
            where key
            .hasPrefix(day)
        {
            if has { ids.insert(String(key.dropFirst(day.count))) }
            else { ids.remove(String(key.dropFirst(day.count))) }
        }
        return ids
    }
    /// So many without a photo are on show and keep their places, though others may have got one since.
    private func standing(_ list: [Suggestion],
                          _ day: Date) -> Int
    {
        list.count { hadPhoto["\(Self.key(day))|\($0.id)"] == false }
    }
    private func remember(_ list: [Suggestion], _ day: Date, hasPhoto: Bool) {
        for s in list { hadPhoto["\(Self.key(day))|\(s.id)"] = hasPhoto }
    }

    private static func on(_ day: Date, _ list: [Suggestion]) -> [Suggestion] {
        list.map { s in
            var s = s
            s.day = day
            return s
        }
    }

    /// Eight in the morning, so many days on.
    private static func morning(_ days: Int, _ now: Date) -> Date {
        SwissTime.calendar.date(
            byAdding: .day,
            value: days,
            to: clock(8, now)
        ) ?? now
    }

    /// Saturday and Sunday, what is still to come of them this week; none on a Sunday.
    static func weekend(after now: Date) -> [Date] {
        let sunday = (8 - SwissTime.calendar.component(.weekday, from: now)) % 7 // (1 is a Sunday)
        return [sunday - 1, sunday].filter { $0 > 0 }.map { morning($0, now) }
    }

    private static func clock(_ hour: Int, _ day: Date) -> Date {
        SwissTime.calendar.date(
            bySettingHour: hour,
            minute: 0,
            second: 0,
            of: day
        ) ?? day
    }
    private static func key(_ day: Date) -> String {
        "\(OpeningHours.WallClock(day).dayNumber)"
    }

    /// To about 100 m: nobody needs to know more.
    private static func rounded(_ p: SportPoint) -> SportPoint {
        SportPoint(
            (p.lon * 1000).rounded() / 1000,
            (p.lat * 1000).rounded() / 1000
        )
    }

    /// To be asked, or asked again: it has left, or it leaves soon and the answer is some minutes old or from somewhere else.
    private func isDue(_ key: String, _ now: Date, _ here: SportPoint) -> Bool {
        guard let a = answers[key] else { return true }
        guard !a.isLate else { return false }
        let age = abs(now.timeIntervalSince(a.at))
        guard age > 0, let t = a.travel else { return false }
        return t.isGone(now) || (t.isSoon(now) && (age >= Self.soonHolds || (age >= Self.movedHolds && SportGeo.distM(
            a.from,
            here
        ) > Self.movedM)))
    }

    /// Forgets what no longer holds: another place, other settings.
    private func settle(_ c: Circumstances, _ now: Date) {
        let here = Self.rounded(c.here)
        if let p = place {
            let m = SportGeo.distM(p.at, here)
            if p.isPosition != c
                .isPosition || (m > Self.sameM && abs(now.timeIntervalSince(p.since)) > Self.sameS) || m > Self
                .elsewhereM
            {
                place = (here, now, c.isPosition)
                answers = [:]
            }
        } else {
            place = (here, now, c.isPosition)
        }
        if home.map({ SportGeo.distM($0, here) > Self.elsewhereM }) ?? true { (home, kept) = (here, [:]) }
        if options != c.options { (options, answers) = (c.options, [:]) }
        answers = answers.filter { abs(now.timeIntervalSince($0.value.at)) < Self.holds }
        lifts = lifts.filter { abs(now.timeIntervalSince($0.value.at)) < Self.holds }
        isAroundMap = !c.isPosition
    }

    /// The suggestions of a day; each choice is on show while the next one is worked out, those that may still go as grey rows for a while. nil: cancelled.
    /// - Parameters:
    ///   - part: which of the day's choices it is
    ///   - isCover: there one without a way goes, late or not
    private func fill(
        _ c: Circumstances,
        _ start: Date,
        asked: Date,
        leaving: Date?,
        count: Int,
        without: Set<String>,
        beside: [SportPoint],
        last: Set<Suggestion.Kind> = [],
        pictured: Set<String>? = nil,
        part: Slot.Part = .cover,
        isCover: Bool = false,
        _ asks: inout Asks,
        _ openLifts: ((String) async -> Int?)?,
        _ ask: @escaping Ask,
        show: @escaping ([Suggestion]) -> Void
    ) async -> [Suggestion]? {
        let day = Self.key(start), slot = Slot(day: day, part: part), here = place?.at ?? c.here
        let patient = ContinuousClock.now + patience
        var answered: [String] = [], isEnough = false
        // (one of the weekend that has come up to the cover)
        if isCover {
            for key in answers.keys
                where key.hasPrefix(day + "|") && !below
                .contains(where: { key.hasSuffix("|" + $0.id) }) { answers[key]?.isLate = false }
        }
        while true {
            let known = answers.filter { $0.key.hasPrefix(day + "|") && !$0.value.isLate }.map { (
                String($0.key.dropFirst(day.count + 1)),
                $0.value.travel.map { $0.isGone(asked) ? $0.withoutTime : $0 }
            ) }
            let q = ExploreQuestion(
                now: start,
                here: here,
                kinds: c.kinds,
                data: data,
                events: c.events,
                tags: c.tags,
                openLifts: openLifts == nil ? [:] : lifts.compactMapValues(\.open),
                isBarrierFree: c.isBarrierFree,
                travel: Dictionary(uniqueKeysWithValues: known.compactMap { id, t in t.map { (id, $0) } }),
                kept: kept[slot] ?? [],
                without: without,
                beside: beside,
                last: last,
                pictured: pictured,
                isPlain: part == .plain,
                own: isCover || part == .plain ? nil : c.own?(start),
                isFar: part == .more
            )
            let list = Self.inPlace(await Self.choose(q, count), kept[slot] ?? [])
            guard !Task.isCancelled else { return nil }
            // (a photo over the whole screen that promises nothing is worse than another one)
            let lost = isCover ? [] : answered
                .filter { id in front[day]?.contains(id) == true && !list.contains { $0.id == id } }
            answered = []
            if !lost.isEmpty {
                for id in lost { answers["\(day)|\(id)"]?.isLate = true }
                continue
            }
            kept[slot] = list.map(\.id)

            let unknown = list.filter { isDue("\(day)|\($0.id)", asked, c.here) }.prefix(isEnough ? 0 : max(
                0,
                asks.left
            ))
            let isLiftTime = openLifts != nil && asked >= Self.clock(Self.liftHour, asked)
            let areas = isLiftTime ? list.filter { $0.kind == .ski && lifts[$0.key] == nil }.map(\.key).prefix(max(
                0,
                Self.mostAreas - lifts.count
            )) : []
            // (after a failure one question is enough to see whether there is a network again: the one that has failed the least)
            let some = !isUnanswered ? Array(unknown) : unknown.min { failures[$0.id, default: 0] < failures[
                $1.id,
                default: 0
            ] }.map { [$0] } ?? []
            let open = ContinuousClock
                .now >= patient ? [] : Set(some.filter { $0.travel == nil && $0.km >= Self.besideKm }.map(\.id))
                .union(list.filter { $0.kind == .ski && areas.contains($0.key) }.map(\.id))
                .subtracting(front[day] ?? [])
            var isOver = false, heard: [String: Suggestion] = [:]
            func rows() -> [Suggestion] {
                list.map { s in
                    var row = heard[s.id] ?? s
                    row.isAsked = !isOver && open.contains(s.id) && (heard[s.id] == nil || areas.contains(s.key))
                    return row
                }
            }
            func isRead() {
                front[day, default: []].formUnion(rows().filter { !$0.isAsked }.map(\.id))
            }
            show(rows())
            isRead()
            isReady = true
            guard !unknown.isEmpty || !areas.isEmpty else { return list }
            asks.left -= some.count
            let waiting = open.isEmpty ? nil : Task {
                await wait(patient)
                guard !Task.isCancelled else { return }
                isOver = true
                show(rows())
                isRead()
            }
            // (whoever leaves the page while the lifts are still asked about is shown nothing more)
            let (got, found) = await withTaskCancellationHandler {
                async let states = Self.states(Array(areas), openLifts)
                let got = await Self.times(
                    some.map { ($0, $0.query(leaving: leaving, now: asked)) },
                    Self.rounded(c.here),
                    ask
                ) { id, t in
                    // (a quick answer does not wait for a slow one: where it stays with that, its time is there at once)
                    guard t.minutes != nil else { return }
                    var q = q
                    q.travel[id] = t
                    guard let s = await Self.choose(q, count).first(where: { $0.id == id }),
                          !Task.isCancelled else { return }
                    heard[id] = s
                    show(rows())
                    isRead()
                }
                return (got, await states)
            } onCancel: { waiting?.cancel() }
            waiting?.cancel()
            answered = got.map(\.0)
            guard !Task.isCancelled else { return nil }
            for (area, n) in found { lifts[area] = Lifts(open: n, at: asked) }
            // (those that fail each time say nothing about the network: the next list tries another one, twice at most)
            let isUsual = asks.spared < 2 && (some.map(\.id) == [failedLast] || some.allSatisfy { failures[
                $0.id,
                default: 0
            ] >= 2 })
            var failed = false, isDown = !some.isEmpty
            for (id, r) in got {
                if case .success = r { failures[id] = nil }
                switch r {
                case .success(let t): (answers["\(day)|\(id)"], isDown) = (
                        Answer(travel: t, at: asked, from: c.here),
                        false
                    )
                // (the engine does not take this question: not again for a while)
                case .failure(let e as KanteError) where e.reason == .refused: (answers["\(day)|\(id)"], isDown) = (
                        Answer(travel: nil, at: asked, from: c.here),
                        false
                    )
                case .failure:
                    (failed, failedLast) = (true, id)
                    failures[id, default: 0] += 1
                }
            }
            if !some.isEmpty { isUnanswered = failed }
            // (not one of them: the other days are not asked about either)
            if isDown, isUsual { asks.spared += 1 } else if isDown { asks = Asks(left: 0, isClosed: true) }
            if failed && areas.isEmpty {
                isOver = true
                show(rows())
                isRead()
                return list
            }
            if failed { isEnough = true }
        }
    }

    /// What stays keeps its row; what is new comes where something has gone.
    static func inPlace(_ list: [Suggestion], _ before: [String]) -> [Suggestion] {
        var rows = [Suggestion?](repeating: nil, count: list.count), new: [Suggestion] = []
        for s in list { if let i = before.firstIndex(of: s.id), i < rows.count { rows[i] = s } else { new.append(s) } }
        var next = new.makeIterator()
        return rows.compactMap { $0 ?? next.next() }
    }

    /// A card of the cover promises a journey: as soon as one is known, those without go, and whoever answers late is put behind. While none
    /// is, they say how far away they are. Nothing moves under a finger: a card keeps its place, and one that can be read stays up to the one
    /// in front until its own answer is there; when that is "no way there", `list` has it no longer, and it goes.
    /// - Parameter before: what the cover shows, `readable` which of it is not grey
    static func cover(_ list: [Suggestion], before: [String], inFront: String?, readable: Set<String>) -> [Suggestion] {
        var chosen = list
        if !list.contains(where: \.isAsked), list.contains(where: { $0.travel?.minutes != nil }) {
            let front = inFront ?? before.first, isThere = list.contains { $0.id == front }
            let looked = isThere ? before.firstIndex { $0 == front }
                .map { readable.intersection(before[...$0]) } ?? [] : []
            chosen = list.filter { $0.travel?.minutes != nil || looked.contains($0.id) }
        }
        var new = chosen.filter { !before.contains($0.id) }[...]
        let old = before.compactMap { id in chosen.first { $0.id == id } ?? new.popFirst() }
        return old + new
    }

    @concurrent
    private static func choose(_ q: ExploreQuestion, _ count: Int) async -> [Suggestion] {
        q.choose(count)
    }

    /// All asked at the same time; `heard` with each answer as it comes.
    private static func times(
        _ list: [(Suggestion, JourneyTimeQuery)],
        _ here: SportPoint,
        _ ask: @escaping Ask,
        heard: @escaping (String, ExploreTravel) async -> Void
    ) async -> [(String, Result<ExploreTravel, any Error>)] {
        let asks = list.map { s, at in (s.id, Task {
            let t = try await ask(s, here, at)
            await heard(s.id, t)
            return t
        }) }
        return await withTaskCancellationHandler {
            var out: [(String, Result<ExploreTravel, any Error>)] = []
            for (id, a) in asks { out.append((id, await a.result)) }
            return out
        } onCancel: { asks.forEach { $0.1.cancel() } }
    }

    private static func states(_ areas: [String], _ open: ((String) async -> Int?)?) async -> [(String, Int?)] {
        guard let open else { return [] }
        var out: [(String, Int?)] = []
        for a in areas where !Task.isCancelled { out.append((a, await open(a))) }
        return out
    }
}
