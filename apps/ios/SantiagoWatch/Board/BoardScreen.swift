import SwiftUI

/// What leaves from a stop: it asks by itself while it is on show, and by a pull. Old times stay, with their age.
struct BoardScreen: View {
    let stop: OutsideStop
    @Environment(WatchModel.self) private var model

    var body: some View {
        let board = model.boards.boards[stop.uic], words = model.words
        Ticking(turns: board?.upcoming(.now).prefix(20).map { $0.date.timeIntervalSince1970 + KeptBoard.staysS + 0.1 } ?? []) { now in
            let shown = BoardShown(stop: stop, board: board, words: words, now: Date(timeIntervalSince1970: now))
            List {
                VStack(alignment: .leading, spacing: 2) {
                    FittedName(name: stop.name, size: 24 * WatchSize.k).accessibilityAddTraits(.isHeader)
                    if let age = age(board, now) { Age(age, at: board?.at?.timeIntervalSince1970, words) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainRow(top: 0, bottom: 4)
                if board == nil { BoardWaits().plainRow() } else if let empty = shown.empty {
                    Says(text: empty).plainRow()
                } else {
                    ForEach(Array(shown.rows.enumerated()), id: \.offset) { i, d in
                        DepartureRow(departure: d, now: now, words: words, isFirst: d == shown.first).plainRow()
                    }
                }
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
        .task(id: model.isOnShow(.board(stop))) {
            if model.isOnShow(.board(stop)) { await model.boards.keep(stop, engine: model.state.engine) }
        }
    }

    /// "As of 09:41", where they are of a while ago or nothing new came.
    private func age(_ b: KeptBoard?, _ now: Double) -> String? {
        guard let b, !b.isUnknown, let at = b.at else { return nil }
        let isOld = b.fails >= WatchAsks.pausesS.count || now - at.timeIntervalSince1970 >= KeptWays.freshS
        return isOld ? b.status(model.words) : nil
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
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                TripBadge(badge: d.badge(words)).opacity(d.cancelled ? 0.5 : 1)
                Late(minutes: d.cancelled ? 0 : d.late).font(.callout)
                Spacer(minLength: 0)
                if d.cancelled {
                    Text(verbatim: d.time).font(.title3).monospacedDigit().strikethrough().foregroundStyle(Palette.small)
                } else { Minutes(until: Double(d.dep), now: now, words: words, size: 22) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if d.cancelled {
                    Text(verbatim: words.cancelled).fontWeight(.semibold).foregroundStyle(Palette.alert).fixedSize()
                }
                FittedLine(text: d.to, size: 16, isTall: !d.cancelled).foregroundStyle(isFirst ? Palette.ink : Palette.small)
                Spacer(minLength: 0)
                if let p = d.platform, !d.cancelled {
                    if isFirst || d.planned != nil { TripSign(sign: p, size: p.count > 2 ? 14 : 17, isChanged: d.planned != nil) } else {
                        Text(verbatim: p).monospacedDigit().foregroundStyle(Palette.small).fixedSize().padding(.trailing, 5)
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
