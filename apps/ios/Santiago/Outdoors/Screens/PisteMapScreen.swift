import SwiftUI
import UIKit

/// The lift company's piste map over the whole screen: to move, to zoom, with a dot where you are (apps/web/src/extensions/ski/index.ts `openMap`).
struct PisteMapScreen: View {
    let area: SportAreaInfo
    let map: PisteMap
    /// Where you are.
    let position: SportPoint?
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var hasFailed = false

    var body: some View {
        let spot = position.flatMap(map.spot)
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if let image {
                PisteMapView(
                    image: image,
                    size: CGSize(width: map.width, height: map.height),
                    spot: spot,
                    name: area.name
                ).ignoresSafeArea()
            } else if hasFailed {
                SheetNote("The piste map did not load.", symbol: "map") {
                    HStack {
                        Button("Try again") { hasFailed = false }.buttonStyle(.feltBordered)
                        Link("Open it in the browser", destination: map.url).buttonStyle(.bordered)
                    }
                }
            } else {
                ProgressView { Text("Loading the piste map…") }.controlSize(.large)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(
                width: 30,
                height: 30
            ) }
            .buttonStyle(.feltGlass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")
            .padding(.trailing, 16)
        }
        .overlay(alignment: .bottom) {
            if image != nil, spot == nil {
                Text("You are not on this map.").font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(
                    .vertical,
                    10
                ).glassEffect().padding(.bottom, 8)
            }
        }
        .task(id: hasFailed) {
            guard !hasFailed, image == nil else { return }
            image = await Self.load(map)
            if !Task.isCancelled { hasFailed = image == nil }
        }
        .accessibilityAction(.escape) { dismiss() }
    }

    nonisolated static let maxBytes = 40_000_000

    /// The picture, ready to draw; nil when it did not come, or is not the one the places were marked on.
    @concurrent
    private static func load(_ map: PisteMap) async -> UIImage? {
        guard let (file, response) = try? await URLSession.shared.download(for: URLRequest(
            url: map.url,
            timeoutInterval: 30
        )) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard response.isOK, let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= maxBytes,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let about = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  nil
              ) as? [CFString: Any],
              about[kCGImagePropertyPixelWidth] as? Double == map.width,
              about[kCGImagePropertyPixelHeight] as? Double == map.height,
              let picture = CGImageSourceCreateImageAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ) else { return nil }
        return UIImage(cgImage: picture)
    }
}

/// The picture in a scroll view, one point for each of its pixels at zoom 1.
private struct PisteMapView: UIViewRepresentable {
    let image: UIImage
    let size: CGSize
    let spot: CGPoint?
    let name: String

    func makeUIView(context: Context) -> PisteScrollView {
        PisteScrollView(
            image: image,
            size: size,
            label: String(localized: "The piste map of \(name), from its lift company")
        )
    }
    func updateUIView(_ view: PisteScrollView, context: Context) {
        view.spot = spot
    }
}

private final class PisteScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture: UIImageView
    private let dot = UIView(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
    private let size: CGSize
    private var laidOut = CGSize.zero
    /// Where you are, in the picture's pixels.
    var spot: CGPoint? { didSet { if spot != oldValue { placeDot() } } }

    init(image: UIImage, size: CGSize, label: String) {
        self.size = size
        picture = UIImageView(image: image)
        super.init(frame: .zero)
        picture.frame = CGRect(origin: .zero, size: size)
        picture.isAccessibilityElement = true
        picture.accessibilityLabel = label
        picture.accessibilityTraits = .image
        dot.backgroundColor = .systemBlue
        dot.layer.cornerRadius = 11
        dot.layer.borderWidth = 3
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.shadowOpacity = 0.35
        dot.layer.shadowRadius = 4
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        dot.isUserInteractionEnabled = false
        dot.isAccessibilityElement = true
        dot.accessibilityLabel = String(localized: "You are here")
        dot.isHidden = true
        addSubview(picture)
        addSubview(dot)
        contentSize = size
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        decelerationRate = .fast
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0, bounds.height > 0 else { return }
        let first = laidOut == .zero,
            middle = first ? spot ?? CGPoint(x: size.width / 2, y: size.height / 2) : center(in: laidOut),
            before = zoomScale
        laidOut = bounds.size
        let fit = min(bounds.width / size.width, bounds.height / size.height), fill = max(
            bounds.width / size.width,
            bounds.height / size.height
        )
        minimumZoomScale = fit
        maximumZoomScale = max(2, fill)
        zoomScale = first ? fill : min(maximumZoomScale, max(fit, before))
        keepInMiddle()
        // (at the start it fills the screen, with you in the middle)
        contentOffset = CGPoint(
            x: clamp(middle.x * zoomScale - bounds.width / 2, contentSize.width - bounds.width, contentInset.left),
            y: clamp(middle.y * zoomScale - bounds.height / 2, contentSize.height - bounds.height, contentInset.top)
        )
        placeDot()
    }

    private func clamp(_ v: CGFloat, _ most: CGFloat, _ inset: CGFloat) -> CGFloat {
        most <= 0 ? -inset : min(
            most,
            max(0, v)
        )
    }

    /// What is in the middle of the screen, in the picture's pixels.
    private func center(in bounds: CGSize) -> CGPoint {
        CGPoint(
            x: (contentOffset.x + bounds.width / 2) / zoomScale,
            y: (contentOffset.y + bounds.height / 2) / zoomScale
        )
    }

    private func keepInMiddle() {
        contentInset = UIEdgeInsets(
            top: max(0, (bounds.height - contentSize.height) / 2),
            left: max(0, (bounds.width - contentSize.width) / 2),
            bottom: 0,
            right: 0
        )
    }

    private func placeDot() {
        dot.isHidden = spot == nil
        if let spot { dot.center = CGPoint(x: spot.x * zoomScale, y: spot.y * zoomScale) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        picture
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        keepInMiddle()
        placeDot()
    }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        let fill = max(bounds.width / size.width, bounds.height / size.height), at = tap.location(in: picture)
        let near = zoomScale < maximumZoomScale * 0.95 ? min(maximumZoomScale, zoomScale * 2.5) : fill
        let shown = CGSize(width: bounds.width / near, height: bounds.height / near)
        zoom(
            to: CGRect(x: at.x - shown.width / 2, y: at.y - shown.height / 2, width: shown.width, height: shown.height),
            animated: !UIAccessibility.isReduceMotionEnabled
        )
    }
}

extension Outdoors {
    /// The piste map of where you are, for the map's ••• menu; nil away from the slopes.
    var mapHere: OpenMap? {
        guard let at = ski.pisteMap, let area = ski.areas.first(where: { $0.id == at.area }) else { return nil }
        return OpenMap(area: area, map: at.map)
    }

    /// A piste map: the picture over everything, or the lift company's page in the browser.
    func open(_ map: PisteMap, of area: SportAreaInfo, _ openURL: OpenURLAction) {
        if map.isPicture { show(OpenMap(area: area, map: map)) } else { openURL(map.url) }
    }
}
