import SwiftUI

/// What leaves from a stop: it asks by itself while it is on show, and by a pull. Old times stay, with their age.
struct BoardScreen: View {
    let stop: OutsideStop
    @Environment(WatchModel.self) private var model
    @State private var edges: [WatchSpot] = []

    var body: some View {
        let board = model.boards.boards[stop.uic], words = model.words, walk = walk
        Ticking(
            turns: board?.upcoming(Date(timeIntervalSince1970: model.time)).prefix(20)
                .map { $0.date.timeIntervalSince1970 + KeptBoard.staysS + 0.1 } ?? [],
            error: model.clockError
        ) { now in
            let rows = board?.ahead(now) ?? [], first = rows.first { !$0.cancelled && !$0.isTooSoon(walk, now) }
            List {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FittedName(name: stop.name, size: 20 * WatchSize.k).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        if let walk { WalkNote(minutes: walk, words: words) }
                    }
                    if let age = rows.isEmpty ? nil : board?.age(words, now: now) {
                        Age(age, at: board?.at?.timeIntervalSince1970, words)
                    } else if !rows.isEmpty, board?.isPlan == true {
                        Age(model.watchWords.timetable, at: nil, words)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainRow(top: -6, bottom: -2)
                if rows.isEmpty {
                    if let why = board?.nothing(words, now: now) {
                        Says(text: why, symbol: why == words.offline ? "wifi.slash" : nil).plainRow()
                    } else { BoardWaits().plainRow() }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, d in
                    // (they are not there in time for it)
                    DepartureRow(departure: d, now: now, words: words, isFirst: d == first).opacity(d.isTooSoon(
                        walk,
                        now
                    ) ? 0.45 : 1).plainRow(top: 1, bottom: 1)
                }
                PhoneButton(link: stop.link).buttonStyle(.glass).plainRow(top: 10).id("end")
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
        }
        .refreshable { await model.boards.ask(stop, engine: model.state.engine) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { if let p = await model.place(of: stop) { model.path.append(.ways(p)) } } } label: {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond")
                }
                .tint(nil)
                .accessibilityLabel(Text(verbatim: model.watchWords.way))
            }
        }
        .task { edges = await model.edges(of: stop) }
        .task(id: model.isOnShow(.board(stop))) {
            if model.isOnShow(.board(stop)) { await model.boards.keep(stop, engine: model.state.engine) }
        }
    }

    /// Minutes to its nearest platform.
    private var walk: Int? {
        guard let here = model.here else { return nil }
        return edges.map { WatchAsks.metres(here, $0) }.min().flatMap(WatchMinutes.walkThere)
    }

}

/// "S15   4 min" over "Rapperswil   2".
struct DepartureRow: View {
    let departure: OutsideDeparture
    let now: Double
    let words: OutsideWords
    var isFirst = false

    var body: some View {
        let d = departure
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                TripBadge(badge: d.badge(words)).opacity(d.cancelled ? 0.5 : 1)
                Late(minutes: d.cancelled ? 0 : d.late).font(.callout)
                Spacer(minLength: 0)
                if d.cancelled {
                    Text(verbatim: d.time).font(.title3).monospacedDigit().strikethrough()
                        .foregroundStyle(Palette.small)
                } else { Minutes(until: Double(d.dep), now: now, words: words, size: 22) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if d.cancelled {
                    Text(verbatim: words.cancelled).fontWeight(.semibold).foregroundStyle(Palette.alert).fixedSize()
                }
                FittedLine(text: d.to, size: 16, isTall: !d.cancelled)
                    .foregroundStyle(isFirst ? Palette.ink : Palette.small)
                Spacer(minLength: 0)
                if let p = d.platform, !d.cancelled {
                    if isFirst || d.planned != nil { TripSign(
                        sign: p,
                        size: p.count > 2 ? 14 : 17,
                        isChanged: d.planned != nil
                    ) } else {
                        Text(verbatim: p).monospacedDigit().foregroundStyle(Palette.small).fixedSize().padding(
                            .trailing,
                            5
                        )
                    }
                }
            }
            .font(.callout)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(words)))
    }
}

/// Before the first answer: where the rows will stand.
private struct BoardWaits: View {
    var body: some View {
        VStack(spacing: 18) {
            ForEach(0 ..< 3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6).frame(width: 40, height: 20)
                    RoundedRectangle(cornerRadius: 4).frame(width: 110, height: 11)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Palette.quiet)
        .accessibilityHidden(true)
    }
}
