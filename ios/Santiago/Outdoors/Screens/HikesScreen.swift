import SwiftUI
import UniformTypeIdentifiers

/// The hikes: yours, and swisstopo's signed routes on the map or by name (src/extensions/hiking/index.ts `showList`). One that is tapped opens
/// once it is loaded.
struct HikesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @State private var picksFile = false
    @State private var deleting: Hike?
    @FocusState private var isTyping: Bool

    private var store: HikeStore { outdoors.hikes }

    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(spacing: 0) {
                CardField(prompt: "Search hiking routes", text: $store.query, isTyping: $isTyping).padding(.top, 2).padding(.horizontal, 16)
                CardActions {
                    Button { picksFile = true } label: { CardActionTitle("Import GPX", icon: WebIcon.Hike.file) }.buttonStyle(.cardAction).accessibilityLabel("Import a GPX file")
                }
                if !store.yours.isEmpty {
                    CardHeading("Your hikes")
                    ForEach(store.yours) { h in
                        row(h.row, line: h.line, isFirst: h.id == store.yours.first?.id).contextMenu {
                            ShareLink(item: GpxDocument(hike: h), preview: SharePreview(h.name)) { Label("Export as GPX", systemImage: "square.and.arrow.up") }
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = h }
                        }
                    }
                }
                CardHeading(store.isSearch ? "Routes" : "On the map")
                if store.isLooking { CardEmpty(text: Text("Loading…")) } else if let note = store.emptyNote {
                    CardEmpty(text: Text(verbatim: note))
                    if store.isUnreachable { CardActions { Button("Try again") { store.look() }.buttonStyle(.cardAction) } }
                } else {
                    ForEach(store.found) { row($0, line: $0.stretch, isFirst: $0.id == store.found.first?.id) }
                }
                CardCredit(text: Text(verbatim: Wanderland.attribution))
            }
            .sheetFits()
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .sheetHead {
            SheetHeader(Text("Hikes"), subtitle: store.isLoading ? Text("Loading the route…") : Text("Signed routes in Switzerland and your own"), onClose: { app.close(.hikes) })
        }
        .accessibilityAction(.escape) { app.close(.hikes) }
        .onChange(of: isTyping) { _, typing in if typing { app.detent = .full } }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.gpx, .xml]) { result in
            if case .success(let url) = result { Task { await store.importFile(url) } }
        }
        .deletesHike($deleting, from: store)
    }

    private func row(_ r: HikeRow, line: String, isFirst: Bool) -> some View {
        CardRow(Text(verbatim: r.name), line: line.isEmpty ? nil : Text(verbatim: line), isFirst: isFirst) {
            isTyping = false
            store.open(r.id)
        } sign: {
            if r.sign == nil { IconDisc(icon: WebIcon.Addon.hiking, glyph: 20, line: 2) } else { HikeSign(row: r) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A signed route's number on its green field, as on the signposts (`.hk-sign`); nothing for yours.
struct HikeSign: View {
    let row: HikeRow
    /// At the head of its card.
    var isBig = false

    var body: some View {
        if let sign = row.sign {
            let size: CGFloat = isBig ? 40 : 36, type: CGFloat = sign.number > 99 ? (isBig ? 17 : 15) : isBig ? 23 : 20
            Text(verbatim: "\(sign.number)")
                .font(.system(size: type, weight: .black)).italic().tracking(type * -0.02)
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color(hex: 0x4AAC24))
                .accessibilityLabel(Text(verbatim: sign.label))
        }
    }
}

// MARK: GPX files

nonisolated extension UTType { static let gpx = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml) }

/// A hike as a GPX file, written when the share sheet asks for it.
nonisolated struct GpxDocument: Transferable {
    let hike: Hike

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gpx) { doc in
            let file = GpxFile(doc.hike), files = FileManager.default, tmp = files.temporaryDirectory
            for old in (try? files.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("gpx-") { try? files.removeItem(at: old) }
            let folder = tmp.appending(path: "gpx-\(UUID().uuidString)")
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: file.name)
            try Data(file.text.utf8).write(to: url)
            return SentTransferredFile(url)
        }
    }
}

extension View {
    /// "Delete “X” from this device?"
    func deletesHike(_ hike: Binding<Hike?>, from store: HikeStore, then done: @escaping () -> Void = {}) -> some View {
        confirmationDialog(Text("Delete “\(hike.wrappedValue?.name ?? "")” from this device?"), isPresented: Binding { hike.wrappedValue != nil } set: { if !$0 { hike.wrappedValue = nil } },
                           titleVisibility: .visible, presenting: hike.wrappedValue) { h in
            Button("Delete", role: .destructive) {
                if store.delete(h) { done() }
            }
        }
    }
}
