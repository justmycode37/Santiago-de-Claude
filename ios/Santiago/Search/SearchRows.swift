import SwiftUI

extension SearchIcon.Tint {
    var color: Color {
        switch self {
        case .navy: return Palette.navy
        case .rose: return Palette.rose
        case .sun: return Palette.sun
        case .tang: return Palette.tang
        }
    }

    /// The glyph on it: white, but navy on sun.
    var ink: Color { self == .sun ? Palette.navy : .white }
}

/// The round icon of a result: a glyph on a disc of the palette.
struct SearchIconView: View {
    let icon: SearchIcon
    var size: CGFloat = 36

    var body: some View {
        Circle()
            .fill(icon.tint.color)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: icon.symbol)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(icon.tint.ink)
            }
            .accessibilityHidden(true)
    }
}

/// A place's photo (or its brand's logo) as a small square; the kind's icon while there is none.
struct PlaceThumbnail: View {
    let url: URL?
    var isLogo = false
    let icon: SearchIcon
    var size: CGFloat = 44

    var body: some View {
        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill).padding(isLogo ? 4 : 0)
                default:
                    SearchIconView(icon: icon, size: size * 0.8)
                }
            }
            .frame(width: size, height: size)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
        } else {
            SearchIconView(icon: icon, size: size * 0.8).frame(width: size, height: size)
        }
    }
}

/// One row of a list: icon or photo, name, grey line, and what is known of whether it is open.
struct ResultRow: View {
    let title: String
    let subtitle: String
    let icon: SearchIcon
    var photo: URL?
    var photoIsLogo = false
    var openText: String?
    var openNow: Bool?
    var accessory: String?

    var body: some View {
        HStack(spacing: 12) {
            PlaceThumbnail(url: photo, isLogo: photoIsLogo, icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if let openLine {
                    Text(openLine).font(.caption.weight(.semibold)).foregroundStyle(openNow == false ? Palette.alert : Palette.accentInk)
                }
            }
            Spacer(minLength: 0)
            if let accessory {
                Image(systemName: accessory).font(.footnote).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    /// The open line, unless the grey line says it already.
    private var openLine: String? {
        guard let t = openText, !t.isEmpty, !subtitle.contains("Open"), !subtitle.contains("Closed") else { return nil }
        return t
    }
}

extension ResultRow {
    init(_ r: SearchResult) {
        self.init(title: r.title, subtitle: r.subtitle, icon: r.icon, photo: r.photo.flatMap(URL.init(string:)), photoIsLogo: r.photoIsLogo,
                  openText: r.openText, openNow: r.openNow)
    }
}

/// A section's heading in the sheet's lists.
struct SheetHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            Spacer()
            trailing()
        }
        .padding(.top, 14)
        .padding(.bottom, 2)
    }
}

extension SheetHeading where Trailing == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}

/// The map's pin for a search result: a teardrop in the colour of its kind; the open one is larger.
struct SearchPinView: View {
    let icon: SearchIcon
    var selected = false

    var body: some View {
        VStack(spacing: -4) {
            Circle()
                .fill(icon.tint.color)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .overlay {
                    Image(systemName: icon.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(icon.tint.ink)
                }
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(icon.tint.color)
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .scaleEffect(selected ? 1.3 : 1, anchor: .bottom)
        .animation(.spring(duration: 0.2), value: selected)
    }
}
