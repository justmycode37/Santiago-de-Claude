import CoreImage
import Vision

/// Apple's text reader (Vision, on the device, nothing to bundle) over a camera picture or a part of it. It stands in for the web
/// app's PP-OCR; how it is set was measured on the web's photos of stop signs (docs/ar.md).
nonisolated enum TextRecognizer {
    struct Settings: Sendable {
        /// The least height of a line, as a share of the part read. Small text costs time.
        var minimumHeight: Float
        /// At most this many lines, the largest first.
        var lines: Int
        /// The longest side the picture is read at, in pixels.
        var side: Double

        /// A stop sign somewhere in the picture.
        static let sign = Settings(minimumHeight: 0, lines: 30, side: 1920)
        /// A vehicle's display, cut out close.
        static let display = Settings(minimumHeight: 0, lines: 8, side: 1920)
    }

    /// Signs and displays carry names, not sentences: the reader's correction would turn them into words, unless it is told the names.
    static let languages = ["de-DE", "fr-FR", "it-IT"]

    /// Reads the part `region` (shares of the picture, from its top left; nil: all of it) of an upright picture. The boxes are shares
    /// of the whole picture.
    static func read(
        _ picture: CIImage,
        region: TextBox? = nil,
        settings: Settings,
        names: [String] = [],
        context: CIContext
    ) throws -> [SeenText] {
        let size = picture.extent.size
        guard size.width > 0, size.height > 0 else { return [] }
        let r = region ?? TextBox(0, 0, 1, 1)
        let x0 = max(0, r.x * size.width).rounded(), y0 = max(0, r.y * size.height).rounded()
        let w = min(size.width - x0, (r.w * size.width).rounded()), h = min(
            size.height - y0,
            (r.h * size.height).rounded()
        )
        guard w >= 24, h >= 12 else { return [] }
        // (Core Image counts from the bottom left)
        var part = picture.cropped(to: CGRect(
            x: picture.extent.minX + x0,
            y: picture.extent.minY + size.height - y0 - h,
            width: w,
            height: h
        ))
        let scale = min(1, settings.side / max(w, h))
        if scale < 1 { part = part.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale),
            highQualityDownsample: true
        ) }
        guard let image = context.createCGImage(part, from: part.extent.integral) else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = !names.isEmpty
        request.customWords = names
        request.minimumTextHeight = settings.minimumHeight
        try VNImageRequestHandler(cgImage: image).perform([request])
        let found = (request.results ?? []).compactMap { o -> SeenText? in
            guard let best = o.topCandidates(1).first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines), b = o.boundingBox
            guard !text.isEmpty else { return nil }
            return SeenText(
                text: text,
                box: TextBox((x0 + b.minX * w) / size.width, (y0 + (1 - b.maxY) * h) / size.height,
                             b.width * w / size.width, b.height * h / size.height),
                score: Double(best.confidence)
            )
        }
        return found.count <= settings
            .lines ? found : Array(found.sorted { $0.box.area > $1.box.area }.prefix(settings.lines))
    }
}
