import SwiftUI

/// Settings › Acknowledgements: whose data, photos, models and code the app has, each with its notice and licence.
struct AcknowledgementsScreen: View {
    var body: some View {
        SetPage(Text("Acknowledgements")) {
            SetHead("Data and photos", isFirst: true)
            SetGroup { ForEach(Acknowledgement.data, content: row) }
            SetHead("Software and models")
            SetGroup { ForEach(Acknowledgement.software, content: row) }
            SetFoot("The texts and pictures of events belong to their organisers, piste maps to the ski areas.")
        }
    }

    private func row(_ item: Acknowledgement) -> some View {
        NavigationLink(value: SettingsPlace.acknowledgement(item.name)) { SetRow(nil, Text(verbatim: item.name)) { SetChevron() } }.buttonStyle(.setRow)
    }
}

/// One of them: what it is used for, its notice, where it is from, and its licence.
struct AcknowledgementScreen: View {
    let item: Acknowledgement
    @State private var licence: [LicenceText.Paragraph] = []

    var body: some View {
        SetPage(Text(verbatim: item.name), back: Text("Acknowledgements")) {
            SetProse {
                Text(item.use)
                if let change = item.change { Text(change) }
            }
            SetProse {
                Text(verbatim: item.notice).textSelection(.enabled)
                if let name = item.licence { Text(verbatim: name).foregroundStyle(Palette.barSecondary) }
                ForEach(item.pages) { page in Link(destination: page.url) { Text(verbatim: page.title) }.tint(Palette.accentInk) }
            }
            .padding(.top, 16)
            if !licence.isEmpty {
                SetHead("Licence")
                SetProse {
                    ForEach(Array(licence.enumerated()), id: \.offset) { _, paragraph in
                        Text(verbatim: paragraph.text).type(13, paragraph.isHeading ? 600 : 400, line: 18.2)
                            .foregroundStyle(paragraph.isHeading ? Palette.barText : Palette.barSecondary)
                            .textSelection(.enabled)
                            .accessibilityAddTraits(paragraph.isHeading ? .isHeader : [])
                    }
                }
                // (the licence itself is English in every language of the app)
                .environment(\.layoutDirection, .leftToRight)
                .environment(\.locale, Locale(identifier: "en"))
            }
        }
        .task {
            guard let text = item.text else { return }
            licence = text.load() + (item.exception.map { [.init(text: $0)] } ?? [])
        }
    }
}
