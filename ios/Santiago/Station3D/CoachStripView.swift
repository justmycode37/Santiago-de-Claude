import SwiftUI

/// The train's coaches in a row as they stand at the platform (sector A on the left): class, number, wheelchair, bike
/// and family spaces, closed coaches struck through, where the train splits, and the coach to take in the way's
/// yellow with navy text.
struct CoachStripView: View {
    let coaches: [TrainCoach]
    let chosen: Int?
    /// Sector letters to show under the coaches.
    var showSectors = true

    /// Sector A on the left: the coaches in the order their first sector letter runs.
    private var ordered: [(idx: Int, coach: TrainCoach)] {
        let pairs = coaches.enumerated().map { ($0.offset, $0.element) }
        let firsts = pairs.compactMap { $0.1.sectors.first }
        let reversed = firsts.count >= 2 && (firsts.first ?? "") > (firsts.last ?? "")
        return reversed ? pairs.reversed() : pairs
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 3) {
                    ForEach(ordered, id: \.idx) { item in
                        cell(item.coach, chosen: item.idx == chosen).id(item.idx)
                    }
                }
                .padding(.horizontal, 2)
            }
            .onAppear { if let chosen { proxy.scrollTo(chosen, anchor: .center) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Coaches of the train")
    }

    @ViewBuilder
    private func cell(_ c: TrainCoach, chosen: Bool) -> some View {
        let w = max(34, min(80, c.length * 2.2))
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: c.kind == .loco ? 10 : 5)
                    .fill(chosen ? Palette.line : c.kind == .loco ? Color.secondary.opacity(0.35) : Palette.accent.opacity(c.closed ? 0.12 : 0.18))
                RoundedRectangle(cornerRadius: c.kind == .loco ? 10 : 5)
                    .strokeBorder(chosen ? Palette.accent : Color.clear, lineWidth: 2)
                VStack(spacing: 1) {
                    Text(classText(c))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(chosen ? Palette.accent : c.classes == .first ? Palette.accentInk : .primary)
                        .strikethrough(c.closed)
                    HStack(spacing: 2) {
                        if c.wheelchair { Image(systemName: "figure.roll") }
                        if c.bike { Image(systemName: "bicycle") }
                        if c.family { Image(systemName: "figure.and.child.holdinghands") }
                        if c.kind == .restaurant { Image(systemName: "fork.knife") }
                    }
                    .font(.system(size: 9))
                    .foregroundStyle(chosen ? Palette.accent : .secondary)
                }
            }
            .frame(width: w, height: 40)
            if c.classes == .first || c.classes == .both {
                Rectangle().fill(Palette.accent).frame(width: w * 0.7, height: 2)
            } else { Color.clear.frame(width: w, height: 2) }
            if showSectors {
                Text(c.sectors.joined())
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let n = c.number { Text("\(n)").font(.caption2).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility(c, chosen: chosen))
    }

    private func classText(_ c: TrainCoach) -> String {
        switch c.kind {
        case .loco: return "⏵"
        case .restaurant: return "🍴"
        case .luggage, .other: return "–"
        default:
            switch c.classes {
            case .first?: return "1"
            case .second?: return "2"
            case .both?: return "1|2"
            case nil: return "–"
            }
        }
    }

    private func accessibility(_ c: TrainCoach, chosen: Bool) -> String {
        var parts: [String] = []
        if chosen { parts.append("Get on here") }
        switch c.kind {
        case .loco: parts.append("Locomotive")
        case .restaurant: parts.append("Dining car")
        default:
            if let cls = c.classes { parts.append(cls == .first ? "1st class" : cls == .second ? "2nd class" : "1st and 2nd class") }
        }
        if let n = c.number { parts.append("coach \(n)") }
        if !c.sectors.isEmpty { parts.append("sector \(c.sectors.joined(separator: ", "))") }
        if c.closed { parts.append("closed") }
        if c.wheelchair { parts.append("wheelchair spaces") }
        if c.bike { parts.append("bikes") }
        if c.family { parts.append("family zone") }
        if let g = c.goesTo { parts.append("goes to \(g)") }
        return parts.joined(separator: ", ")
    }
}

/// The occupancy forecast per class: few / some / many people, as three bars.
struct CrowdBars: View {
    let label: String
    let level: Int?

    var body: some View {
        if let level {
            HStack(spacing: 3) {
                Text(label).font(.caption.weight(.semibold))
                HStack(spacing: 2) {
                    ForEach(1...3, id: \.self) { i in
                        Capsule().fill(i <= level ? (level == 3 ? Palette.alert : level == 2 ? Palette.warn : Palette.accentInk) : Color.secondary.opacity(0.25))
                            .frame(width: 6, height: CGFloat(5 + i * 3))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) class: \(level == 1 ? "few people" : level == 2 ? "some people" : "many people") expected")
        }
    }
}
