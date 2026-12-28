import SwiftUI

/// What the share sheet knows and does.
@Observable
final class ShareModel {
    enum Phase: Equatable { case reading, place(title: String, detail: String?, isSearch: Bool), nothing, abroad,
                                 waiting(title: String), unavailable
    }
    private(set) var phase = Phase.reading
    let words: ShareWords
    let isRightToLeft: Bool
    /// So long it waits for what the other app hands over.
    static let readsS = 5.0
    @ObservationIgnored private var shared = SharedPlace.Shared()
    @ObservationIgnored private let store: OutsideStore
    @ObservationIgnored let done: () -> Void

    init(store: OutsideStore = .shared, done: @escaping () -> Void) {
        (self.store, self.done) = (store, done)
        let told = store.told
        (words, isRightToLeft) = (told?.share ?? .own, told?.isRightToLeft ?? false)
    }

    /// Nothing came in time; should it still come, it is shown.
    func giveUp() {
        if phase == .reading { phase = .nothing }
    }

    func found(_ s: SharedPlace.Shared) {
        shared = s
        guard let p = SharedPlace(s) else { phase = .nothing; return }
        if let at = p.at {
            guard at.inSwitzerland else { phase = .abroad; return }
            let spot = String(format: "%.4f, %.4f", at.lat, at.lon)
            phase = .place(title: p.name ?? spot, detail: p.name == nil ? nil : spot, isSearch: false)
        } else {
            phase = .place(title: p.name ?? p.q ?? "", detail: p.name == nil ? nil : p.q, isSearch: true)
        }
    }

    func plan() {
        guard case .place(let title, _, _) = phase else { return }
        guard store.isShared else { phase = .unavailable; return }
        // (no more of it than is read)
        func short(_ s: String?) -> String? {
            s.map { String($0.prefix(SharedPlace.maxField)) }
        }
        store.wait(SharedWaiting(
            title: short(shared.title),
            text: short(shared.text),
            url: short(shared.url),
            at: .now
        ))
        phase = .waiting(title: title)
    }
}

/// The place, large, and one filled button; then what to do next.
struct ShareScreen: View {
    let model: ShareModel

    var body: some View {
        let w = model.words
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                Button(action: model.done) {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(
                        width: 30,
                        height: 30
                    )
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(Text(verbatim: w.cancel))
            }
            // (large text does not fit the small sheet)
            ScrollView {
                Group {
                    switch model.phase {
                    case .reading: ProgressView { Text(verbatim: w.reading) }.frame(maxWidth: .infinity)
                    case .place(let title, let detail, let isSearch): place(title, detail, isSearch ? w.search : nil)
                    case .waiting(let title): note("checkmark", title, w.waits)
                    case .nothing: note("mappin.slash", w.none, nil)
                    case .abroad: note("mappin.slash", w.abroad, nil)
                    case .unavailable: note("exclamationmark.triangle", w.unavailable, nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if case .place = model.phase { main(w.trip) { withAnimation(.smooth) { model.plan() } } }
            else if model.phase != .reading { main(
                w.done,
                action: model.done
            ) }
        }
        .padding(20)
        .tint(Palette.accent)
        .environment(\.layoutDirection, model.isRightToLeft ? .rightToLeft : .leftToRight)
        .sensoryFeedback(.success, trigger: model.phase) { _, now in if case .waiting = now { true } else { false } }
    }

    private func place(_ title: String, _ detail: String?, _ hint: String?) -> some View {
        note(
            "mappin",
            title,
            detail,
            hint
        )
    }

    private func note(_ symbol: String, _ title: String, _ detail: String?, _ hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.title.weight(.regular)).foregroundStyle(Palette.accentInk)
                .accessibilityHidden(true)
            Text(verbatim: title).font(.title2.bold()).lineLimit(4)
            if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
            if let hint { Text(verbatim: hint).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private func main(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title).font(.headline).foregroundStyle(Palette.onAccent).frame(
            maxWidth: .infinity,
            minHeight: 34
        ) }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}
