import SwiftUI

/// One connection: when to set out, Start, and by the crown its steps.
struct WayScreen: View {
    let journey: OutsideJourney
    @Environment(WatchModel.self) private var model
    /// It asks whether to end the other trip.
    @State private var isAsking = false
    /// Of the ways to a place it is asked for with them: here it has its times of now.
    private var latest: OutsideJourney {
        model.placeOnShow.flatMap { model.ways.kept[$0.spot]?.latest(journey) } ?? journey
    }

    var body: some View {
        let words = model.words
        ScrollView {
            Ticking(turns: [journey.leave, journey.arrive]) { now in
                let j = latest, off = j.off(now)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: j.isOnFoot ? words.walk : WatchMinutes.counts(j.leave, now) ? words.leaveIn : words
                        .leaveAt)
                        .font(.headline).foregroundStyle(Palette.accent)
                    HStack(alignment: .center, spacing: 6) {
                        Minutes(
                            until: j.isOnFoot ? j.end(now) : j.leave,
                            now: now,
                            words: words,
                            size: 42 * WatchSize.k
                        )
                        Spacer(minLength: 0)
                        TimeNote(
                            label: words.arrival, time: OutsideClock.hm(Date(timeIntervalSince1970: j.end(now))),
                            late: j.rides.last.flatMap { $0.lateArr > 0 ? SignedNumber.text(
                                $0.lateArr,
                                isRightToLeft: model.state.isRightToLeft
                            ) : nil }
                        )
                    }
                    LineBadges(journey: j, words: words).padding(.top, 2)
                    if off != nil {
                        Text(verbatim: j.said(words, now: now).title).font(.callout.weight(.semibold))
                            .foregroundStyle(Palette.alert).padding(
                                .top,
                                8
                            )
                    } else if !j.isOnFoot {
                        MainButton(title: model.watchWords.start) {
                            if model.replaces(j) == nil { model.start(j) } else { isAsking = true }
                        }.padding(
                            .top,
                            12
                        )
                        .confirmationDialog(
                            Text(verbatim: OutsideWords.fill(model.watchWords.insteadOf, model.replaces(j) ?? "")),
                            isPresented: $isAsking, titleVisibility: .visible
                        ) { Button { model.start(j) } label: { Text(verbatim: model.watchWords.start) } }
                    }
                    StepsList(steps: WatchStep.all(j, now: now), words: words).padding(.top, 18).id("end")
                }
            }
            .padding(.horizontal, WatchSize.side)
        }
        #if DEBUG
        .onAppear { isAsking = model.made.isReplacing }
        #endif
        .task(id: model.isOnShow(.way(journey))) {
            if model.isOnShow(.way(journey)),
               let place = model.placeOnShow { await model.ways.keep(place) { model.ask(place) } }
        }
    }
}
