import SwiftUI

/// One connection: when to set out, Start, and by the crown its steps.
struct WayScreen: View {
    let journey: OutsideJourney
    /// It is one of the ways to this place; nil: a saved journey, opened from a complication.
    let place: WatchPlace?
    @Environment(WatchModel.self) private var model
    /// It asks whether to end the other trip.
    @State private var isAsking = false
    /// It as it was heard of last.
    @State private var last: WayHeard?

    /// What is known of the ways there; the place is that of now (`WatchModel.asNow`).
    private func known(_ there: WatchPlace?) -> KeptWays? {
        there.flatMap { model.ways.kept[$0.key] }
    }
    /// One of the ways to a place is asked for with them, a saved journey by itself: here it has its times of now.
    private func latest(_ kept: KeptWays?) -> WayHeard {
        let last = last ?? WayHeard(journey: journey, at: journey.asOf)
        guard place == nil else { return kept?.heard(last) ?? last }
        return model.saved(journey.id).map { WayHeard(journey: $0, at: $0.asOf) } ?? last
    }

    var body: some View {
        // (read here, so that a change of them draws the page: what is in `Ticking` is made later)
        let there = place.map { model.asNow($0, now: model.time) }, words = model.words,
            j = latest(known(there)).journey, isOnShow = model.isOnShow(.way(journey, to: place))
        let _ = (model.whereabouts, model.heard.heard, model.ways.kept, last)
        ScrollView {
            Ticking(
                turns: [j.leave, j.goesAt + OutsideJourney.grace + 0.1, j.arrive] + [there?.from?.at]
                    .compactMap(\.self),
                error: model.clockError
            ) { now in
                // (on the way with a trip they go on from another stop by and by)
                let there = place.map { model.asNow($0, now: now) }, kept = known(there), heard = latest(kept),
                    j = heard.journey
                let from = there.map { model.start(to: $0, now: now) }, start = from?.earliest(now) ?? now
                VStack(alignment: .leading, spacing: 0) {
                    if from == .refused {
                        // (when to leave cannot be said, nor from an earlier answer)
                        Says(text: model.noPosition ?? model.watchWords.noPosition, symbol: "location.slash")
                    } else {
                        if let age = age(heard, kept, from, now) { Age(age, at: heard.at, words).padding(.bottom, 2) }
                        else if place == nil ? model.heard.isPlan(j, now: now) : kept?.isPlan(heard) == true {
                            Age(model.watchWords.timetable, at: nil, words).padding(.bottom, 2)
                        }
                        top(j, now, start, words, isPale: from.map { kept?.isAway($0) ?? false } ?? false)
                        StepsList(steps: WatchStep.all(j, now: j.isOnFoot ? start : now), words: words)
                            .padding(.top, 18).id("end")
                    }
                }
                .onChange(of: heard, initial: true) { last = heard }
                .task(id: Asked(isOnShow: isOnShow, key: there?.key)) {
                    guard isOnShow else { return }
                    if let there { await model.ways.keep(there) { model.ask(there) } } else {
                        await model.heard.keep(j, engine: model.state.engine)
                    }
                }
            }
            .padding(.horizontal, WatchSize.side)
        }
        #if DEBUG
        .onAppear { isAsking = model.made.isReplacing }
        #endif
    }

    /// While it stays the same the page goes on asking for the same.
    private nonisolated struct Asked: Equatable {
        var isOnShow: Bool
        /// nil: a saved journey
        var key: WatchPlace.Key?
    }

    private func age(_ heard: WayHeard, _ kept: KeptWays?, _ from: WatchWhere?, _ now: Double) -> String? {
        guard let from else {
            return model.heard.age(heard.journey, model.words, failed: model.watchWords.failed, now: now)
        }
        return (kept ?? KeptWays()).age(heard, from, model.words, now: now)
    }

    /// "Leave in", and once it has left "Leaves at".
    /// - Parameter isSpoken: with the time itself after it (`Minutes`)
    private func label(_ j: OutsideJourney, _ now: Double, _ start: Double, _ words: OutsideWords,
                       isSpoken: Bool = false) -> String
    {
        if j.isOnFoot { return words.walk }
        if j.hasLeft(start) { return words.leavesAt }
        return WatchMinutes.counts(j.leave, now) && !isSpoken ? words.leaveIn : words.leaveAt
    }

    /// When to leave, with which lines, and Start. Once it has left nothing counts down to it and nobody can start it; what did not go is still said.
    /// - Parameter start: when they can set out at the earliest; now, but for a stop they are still on the way to
    @ViewBuilder
    private func top(_ j: OutsideJourney, _ now: Double, _ start: Double, _ words: OutsideWords,
                     isPale: Bool) -> some View
    {
        let hasLeft = j.hasLeft(start), before = j.isOnFoot ? now : min(now, j.leave)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: label(j, now, start, words)).font(.headline).foregroundStyle(Palette.accent)
                .accessibilityLabel(Text(verbatim: label(j, now, start, words, isSpoken: true)))
            Spacer(minLength: 0)
            if let day = j.otherDay(words, now) {
                Text(verbatim: day).font(.footnote).foregroundStyle(Palette.small)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        HStack(alignment: .center, spacing: 6) {
            Group {
                if j.isOnFoot { Minutes(lasting: j.walkMin, words: words, size: 42 * WatchSize.k) }
                else if hasLeft { Minutes(at: j.rides.first?.dep ?? j.leave, size: 42 * WatchSize.k) }
                else { Minutes(until: j.leave, now: now, words: words, size: 42 * WatchSize.k) }
            }
            .foregroundStyle(isPale || hasLeft ? Palette.small : Palette.ink)
            Spacer(minLength: 0)
            TimeNote(
                label: words.arrival, time: OutsideClock.hm(Date(timeIntervalSince1970: j.end(start))),
                late: j.rides.last.flatMap { $0.lateArr > 0 ? SignedNumber.text(
                    $0.lateArr,
                    isRightToLeft: model.state.isRightToLeft
                ) : nil }
            )
        }
        LineBadges(journey: j, words: words).padding(.top, 2)
        if j.off(before) != nil {
            Text(verbatim: j.said(words, now: before).title).font(.callout.weight(.semibold))
                .foregroundStyle(Palette.alert).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
        } else if !j.isOnFoot, !hasLeft {
            MainButton(title: model.watchWords.start) {
                if model.replaces(j) == nil { model.start(j) } else { isAsking = true }
            }
            .padding(.top, 12)
            .confirmationDialog(
                Text(verbatim: OutsideWords.fill(model.watchWords.insteadOf, model.replaces(j) ?? "")),
                isPresented: $isAsking, titleVisibility: .visible
            ) { Button { model.start(j) } label: { Text(verbatim: model.watchWords.start) } }
        }
    }
}
