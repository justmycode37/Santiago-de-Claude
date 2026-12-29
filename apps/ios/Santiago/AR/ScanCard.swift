import SwiftUI

/// Scan's answer on a card of glass: the stop and how it is known, which side of the road, the next ride, what leaves, what else it could be.
struct ScanCard: View {
    let sheet: ScanSheet
    let retry: () -> Void
    let open: (_ uic: Int, _ edge: Int?) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var height = 0.0

    var body: some View {
        ScrollView {
            content
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Double.self, of: { $0.size.height }) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .containerRelativeFrame(.vertical, alignment: .bottom) { h, _ in min(
            height,
            h * (typeSize.isAccessibilitySize ? 0.62 : 0.5)
        ) }
        .clipShape(.rect(cornerRadius: 30, style: .continuous))
        .glassEffect(.overPicture, in: .rect(cornerRadius: 30))
        .animation(still ? nil : .snappy, value: height)
    }

    @ViewBuilder private var content: some View {
        if sheet.uic == nil {
            VStack(alignment: .leading, spacing: 8) {
                if let s = sheet.state { StateMark(text: s, tone: sheet.tone) }
                Text(sheet.hint ?? "").font(.subheadline)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                head
                if !sheet.chips.isEmpty { chips }
                if !sheet.lines
                    .isEmpty { VStack(spacing: 8) { ForEach(sheet.lines, id: \.self) { LineView(line: $0) } } }
                departures
                if let uic = sheet.uic {
                    Button { open(uic, sheet.edge) } label: {
                        Label("Show on map", systemImage: "map").frame(maxWidth: .infinity).padding(
                            .vertical,
                            3
                        )
                    }
                    .mainButton()
                }
                if let p = sheet.photo { PhotoCredit(photo: p) }
                if !sheet.others.isEmpty { others }
            }
        }
    }

    private var head: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: sheet.mode.symbol)
                .font(.title.weight(.regular))
                .foregroundStyle(.primary)
                .rowSymbol(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                if let s = sheet.state { StateMark(text: s, tone: sheet.tone) }
                Text(sheet.name).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                Text(sheet.detail).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var chips: some View {
        FlowLayout(spacing: 6) {
            ForEach(sheet.chips, id: \.self) { c in
                Text(c.text)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(c.strong ? 0.22 : 0.1), in: .rect(cornerRadius: 12, style: .continuous))
            }
        }
    }

    @ViewBuilder private var departures: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sheet.departures) { d in
                HStack(spacing: 10) {
                    Text(SwissTime.clock(d.time)).fontWeight(.semibold).monospacedDigit()
                    LineBadge(d.line, compact: true)
                    Text(d.to).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                    if d
                        .late >
                        0
                    {
                        Text(verbatim: SwissTime.shortDelay(d.late, mark: "′")).fontWeight(.semibold)
                            .foregroundStyle(Palette.alert).accessibilityLabel("\(d.late) minutes late")
                    }
                }
                .font(.subheadline)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                if d.id != sheet.departures.last?.id { Divider() }
            }
            if let n = sheet.note {
                Text(n).font(.footnote).foregroundStyle(.secondary).padding(.top, sheet.departures.isEmpty ? 0 : 6)
                if sheet.canRetry { Button("Try again", action: retry).buttonStyle(.feltBordered).padding(.top, 8) }
            }
        }
    }

    private var others: some View {
        VStack(spacing: 0) {
            ForEach(sheet.others) { o in
                Divider()
                Button { open(o.id, nil) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: o.mode.symbol).foregroundStyle(.secondary).rowSymbol(width: 24)
                        Text(o.name).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        if let m = o.metres { Text("\(m) m").foregroundStyle(.secondary).monospacedDigit() }
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
            }
        }
    }

    private struct StateMark: View {
        let text: String
        let tone: ScanSheet.Tone

        var body: some View {
            Label(
                text,
                systemImage: tone == .good ? "checkmark" : tone == .warning ? "exclamationmark.triangle" : "location"
            )
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tone == .good ? Palette.live : tone == .warning ? Palette.alert : .secondary)
        }
    }

    private struct LineView: View {
        let line: ScanSheet.Line

        private var symbol: String {
            switch line.kind {
            case .fact: "mappin.and.ellipse"
            case .unsure: "questionmark.circle"
            case .route: line.good ? "checkmark" : "arrow.turn.up.right"
            case .warning: "exclamationmark.triangle"
            }
        }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(line.kind == .warning ? Palette.alert : line.good ? Palette.live : .secondary)
                    .rowSymbol(width: 20)
                Text(line.text).foregroundStyle(line.kind == .unsure ? .secondary : .primary).frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                .white.opacity(line.kind == .route || line.kind == .warning ? 0.16 : 0.08),
                in: .rect(cornerRadius: 14, style: .continuous)
            )
        }
    }

    private struct PhotoCredit: View {
        let photo: ScanSheet.Photo

        var body: some View {
            if let page = photo.page { Link(destination: page) { row(linked: true) } } else { row(linked: false) }
        }

        private func row(linked: Bool) -> some View {
            HStack(spacing: 12) {
                if let t = photo.thumb {
                    AsyncImage(url: t) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                        .frame(width: 64, height: 48)
                        .clipShape(.rect(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                }
                Text(photo.credit).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
                if linked {
                    Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
        }
    }
}
