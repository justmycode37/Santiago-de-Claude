import SwiftUI

/// Settings › Acknowledgements: whose data, photos, models and code the app has, each with its notice and licence.
struct AcknowledgementsScreen: View {
    var body: some View {
        GroupedList {
            Section("Data and photos") { ForEach(Acknowledgement.data, content: row) }
            Section { ForEach(Acknowledgement.software, content: row) } header: { Text("Software and models")
            } footer: {
                Text("The texts and pictures of events belong to their organisers, piste maps to the ski areas.")
            }
        }
        .navigationTitle(Text("Acknowledgements"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: Acknowledgement) -> some View {
        NavigationLink(value: SettingsPlace.acknowledgement(item.name)) { Text(verbatim: item.name) }
    }
}

/// One of them: what it is used for, its notice, where it is from, and its licence.
struct AcknowledgementScreen: View {
    let item: Acknowledgement
    @State private var licence: [LicenceText.Paragraph] = []
    /// The photos of Explore, each with whose it is.
    @State private var photos: [ExplorePhotos.Credit] = []

    var body: some View {
        GroupedList {
            Section {
                Text(item.use).wholeText()
                if let change = item.change { Text(change).wholeText() }
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.notice).textSelection(.enabled)
                    if let name = item.licence { Text(verbatim: name).font(.subheadline).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
                ForEach(item.pages) { page in Link(destination: page.url) { Text(verbatim: page.title) } }
            }
            if !photos.isEmpty {
                Section("Photos in Explore") {
                    ForEach(photos) { p in
                        // (two links in one row: each its own, not the row's)
                        VStack(alignment: .leading, spacing: 0) {
                            Link(destination: p.page) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: p.title).foregroundStyle(.primary)
                                    Text(verbatim: p.author).font(.subheadline).foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.leading).frame(
                                    maxWidth: .infinity,
                                    minHeight: 44,
                                    alignment: .leading
                                ).contentShape(Rectangle())
                            }
                            if let terms = p.terms {
                                Link(destination: terms) {
                                    Text(verbatim: p.licence).font(.subheadline).frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                            } else { Text(verbatim: p.licence).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint("Opens in the browser")
                    }
                }
            }
            if !licence.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(licence.enumerated()), id: \.offset) { _, paragraph in
                            Text(verbatim: paragraph.text)
                                .font(paragraph.isHeading ? .footnote.bold() : .footnote)
                                .foregroundStyle(paragraph.isHeading ? .primary : .secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .accessibilityAddTraits(paragraph.isHeading ? .isHeader : [])
                        }
                    }
                    .padding(.vertical, 4)
                } header: { Text("Licence") }
                    // (the licence itself is English in every language of the app)
                    .environment(\.layoutDirection, .leftToRight)
                    .environment(\.locale, Locale(identifier: "en"))
            }
        }
        .navigationTitle(Text(verbatim: item.name))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if item.name == Acknowledgement.photos {
                await ExploreGallery.shared.load()
                photos = ExploreGallery.shared.photos.credits
            }
            guard let text = item.text else { return }
            licence = text.load() + (item.exception.map { [.init(text: $0)] } ?? [])
        }
    }
}
