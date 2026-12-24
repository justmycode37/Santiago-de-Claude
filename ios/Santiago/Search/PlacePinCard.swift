import SwiftUI

/// The small card over the pin of the place that is in the sheet (`.ps-mapcard` in src/app/place-sheet.ts): its photo, its name, what it is and
/// whether it is open. It goes with the map; a tap on it pulls a low sheet up.
struct PlacePinCard: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    private var place: SearchResult? {
        guard case .place(let open) = app.inSheet, open.id == search.selectedID, !app.searching, app.mapCard == nil else { return nil }
        return search.mapPins.first { $0.id == open.id }
    }

    var body: some View {
        if let place { Card(place: place).id(place.id) }
    }

    private struct Card: View {
        let place: SearchResult
        @Environment(AppModel.self) private var app
        @Environment(\.accessibilityReduceMotion) private var still
        @State private var at = MapCardPlace()
        @State private var isIn = false
        /// The map has gone as far as it takes to see it: from then on it is the traveller's.
        @State private var wasSeen = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                if let photo = place.photo.flatMap(URL.init(string:)) {
                    PlaceImage(url: photo, points: 150) { image in
                        Color.clear.frame(height: 104)
                            .overlay { image.resizable().aspectRatio(contentMode: place.photoIsLogo ? .fit : .fill).padding(place.photoIsLogo ? EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18) : EdgeInsets()) }
                            .background(place.photoIsLogo ? .white : .clear)
                            .clipped()
                    } placeholder: { failed in if failed { sign } else { Color.clear.frame(height: 104) } }
                } else { sign }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: place.title).type(13, 700, line: 15.6).lineLimit(2)
                    if let kind = place.category, !kind.isEmpty { small(SearchWords.line(kind)) }
                    if let open = place.openText { small(SearchWords.parts(open).first ?? "") }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
            }
            .frame(width: 150, alignment: .leading)
            .foregroundStyle(Palette.barText)
            .environment(\.webFont, .map)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .background {
                UnevenRoundedRectangle(bottomTrailingRadius: 3).fill(Palette.barBg).frame(width: 14, height: 14).rotationEffect(.degrees(45))
                    .frame(maxHeight: .infinity, alignment: .bottom).offset(y: 7)
            }
            .surface(in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .onTapGesture { if app.detent == .low { app.detent = .mid; Haptics.play(.select) } }
            .dynamicTypeSize(...DynamicTypeSize.xLarge) // (a sign on the map: the sheet has the words in any size)
            .scaleEffect(isIn || still ? 1 : 0.5, anchor: .bottom)
            .opacity(isIn ? 1 : 0)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { at.size = $0 }
            .modifier(StandsOnMap(place: at, corner: Self.corner))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
            .accessibilityHidden(true) // (its pin and the sheet say the same)
            .onAppear {
                at.at = place.coordinate
                app.map.add(at)
                app.map.onUserGesture(at) { [weak at] _ in at?.isMovedByHand = true }
                withAnimation(still ? .linear(duration: 0.3) : WebCurve.bounce.animation(0.3)) { isIn = true }
            }
            .onDisappear { app.map.remove(at) }
            .onChange(of: at.rests) { _, _ in
                guard !wasSeen else { return }
                let screen = app.screen, top = max(screen.top, app.topBar) + 8, free = CGRect(x: 8, y: top, width: screen.size.width - 16, height: screen.size.height - app.sheetHeight - 24 - top)
                guard free.height > at.size.height else { return }
                wasSeen = true
                at.comeInSight(free, map: app.map, corner: Self.corner)
            }
        }

        private var sign: some View { SearchIconView(icon: place.icon, size: 34, glyph: 18).padding(EdgeInsets(top: 9, leading: 9, bottom: 0, trailing: 0)) }

        private func small(_ text: String) -> some View { Text(verbatim: text).type(11, line: 13.75).lineLimit(1) }

        /// Its tip stands 16 points over the place, and is 10 high.
        private static func corner(_ card: CGSize, _ place: CGPoint) -> CGPoint { CGPoint(x: (place.x - card.width / 2).rounded(), y: (place.y - 26 - card.height).rounded()) }
    }
}
