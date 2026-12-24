import SwiftUI
import UniformTypeIdentifiers

/// The hikes: yours, and swisstopo's signed routes on the map or by name (src/extensions/hiking/index.ts).
struct HikesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @State private var picksFile = false
    @State private var deleting: Hike?
    @FocusState private var isTyping: Bool

    private var store: HikeStore { outdoors.hikes }

    var body: some View {
        @Bindable var store = store
        List {
            if !store.yours.isEmpty {
                Section {
                    SheetHeading("Your hikes").padding(.top, -12).plainRow()
                    ForEach(store.yours) { h in
                        row(h.row, line: h.line)
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { deleting = h }.tint(Palette.alertGround) }
                            .contextMenu {
                                ShareLink(item: GpxDocument(hike: h), preview: SharePreview(h.name)) { Label("Export as GPX", systemImage: "square.and.arrow.up") }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = h }
                            }
                    }
                }
            }
            Section {
                SheetHeading(store.isSearch ? "Routes" : "On the map") {
                    if store.isLooking, !store.found.isEmpty { ProgressView().controlSize(.small) }
                }
                .padding(.top, -12)
                .plainRow()
                ForEach(store.found) { row($0, line: $0.stretch) }
                if store.isLooking, store.found.isEmpty {
                    HStack(spacing: 10) { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }.frame(minHeight: 44).plainRow()
                } else if let note = store.emptyNote {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: note).foregroundStyle(.secondary)
                        if store.isUnreachable { Button("Try again") { store.look() }.buttonStyle(.feltBordered) }
                    }
                    .font(.subheadline)
                    .padding(.vertical, 6)
                    .plainRow()
                }
            }
            Section {
                Toggle(isOn: $store.showsNetwork) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All signed routes on the map")
                        Text(verbatim: Wanderland.tilesAttribution).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .tint(Palette.accent)
                .padding(.top, 16)
                .plainRow()
                OutdoorAttribution(text: Wanderland.attribution).padding(.top, 8).plainRow()
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 0)
        .opacity(app.isPeeking ? 0 : 1)
        .softEdges() // (and no bar at the foot: with an `EmptyView` in one the list gets no taps)
        .cardHead {
            VStack(spacing: 0) {
                SheetHeader(Text("Hikes"), subtitle: Text("Signed routes in Switzerland and your own"), onClose: { app.close(.hikes) }) {
                    RoundButton("square.and.arrow.down", label: "Import a GPX file") { picksFile = true }
                }
                if !app.isPeeking { HikeSearchField(text: $store.query, isTyping: $isTyping).padding(.horizontal, 20).padding(.bottom, 8) }
            }
        }
        .ownHeader()
        .accessibilityAction(.escape) { app.close(.hikes) }
        .onChange(of: isTyping) { _, typing in if typing { app.detent = .large } }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.gpx, .xml]) { result in
            if case .success(let url) = result { Task { await store.importFile(url) } }
        }
        .deletesHike($deleting, from: store)
    }

    private func row(_ r: HikeRow, line: String) -> some View {
        Button {
            isTyping = false
            app.open(.outdoor(.hike(r.id)))
        } label: {
            HStack(spacing: 12) {
                HikeSign(row: r)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: r.name)
                    if !line.isEmpty { Text(verbatim: line).font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
    }
}

/// The search field on the sheet, as the one of the home screen.
private struct HikeSearchField: View {
    @Binding var text: String
    var isTyping: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text("Search hiking routes").foregroundStyle(Color.primary.opacity(0.6)))
                .accessibilityLabel("Search hiking routes")
                .focused(isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.feltPlain)
                    .padding(.trailing, -13)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(.fill.tertiary, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { isTyping.wrappedValue = true }
    }
}

/// A signed route's number on its green field, as on the signposts; nothing for yours.
struct HikeSign: View {
    let row: HikeRow
    @ScaledMetric(relativeTo: .body) private var size = 34.0

    var body: some View {
        if let sign = row.sign {
            Text(verbatim: "\(sign.number)")
                .font(.system(size: size * (sign.number > 99 ? 0.42 : 0.56), weight: .black)).italic()
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color(hex: 0x4AAC24))
                .accessibilityLabel(Text(verbatim: sign.label))
        }
    }
}

private extension View {
    /// A row that is no route: in line with the others, without a line under it.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)).listRowSeparator(.hidden).listRowBackground(Color.clear)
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
