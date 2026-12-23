import SwiftUI

/// Settings › Acknowledgements: whose data, photos, models and code the app has, each with its notice and licence.
struct AcknowledgementsScreen: View {
    var body: some View {
        GroupedList {
            Section("Data and photos") { ForEach(Acknowledgement.data, content: row) }
            Section { ForEach(Acknowledgement.software, content: row) } header: { Text("Software and models") } footer: {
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
            if !licence.isEmpty {
                Section {
                    ForEach(Array(licence.enumerated()), id: \.offset) { i, paragraph in
                        Text(verbatim: paragraph.text)
                            .font(paragraph.isHeading ? .footnote.bold() : .footnote)
                            .foregroundStyle(paragraph.isHeading ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityAddTraits(paragraph.isHeading ? .isHeader : [])
                            .listRowInsets(EdgeInsets(top: i == 0 ? 14 : 5, leading: 16, bottom: i == licence.count - 1 ? 14 : 5, trailing: 16))
                    }
                    .listRowSeparator(.hidden)
                } header: { Text("Licence") }
                    // (the licence itself is English in every language of the app)
                    .environment(\.layoutDirection, .leftToRight)
                    .environment(\.locale, Locale(identifier: "en"))
            }
        }
        .environment(\.defaultMinListRowHeight, 10)
        .navigationTitle(Text(verbatim: item.name))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let text = item.text else { return }
            licence = text.load() + (item.exception.map { [.init(text: $0)] } ?? [])
        }
    }
}
