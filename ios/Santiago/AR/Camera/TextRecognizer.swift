import CoreImage
import CoreVideo
import ImageIO
import Vision

/// One line of text Vision read, in the upright picture (0–1, top-left origin), with its words' own boxes.
nonisolated struct RecognizedLine: Sendable {
    var line: SeenText
    var words: [SeenText]
}

/// Apple's on-device OCR (Vision `VNRecognizeTextRequest`) over a camera picture or a part of it: nothing to bundle,
/// works offline. Stands in for the web app's Tesseract (signs) and PP-OCR (vehicle displays).
nonisolated enum TextRecognizer {
    /// Reads `buffer` shown upright with `orientation`; `crop`: only this part of the upright picture (0–1, top-left
    /// origin), read at full resolution, as the web reads one vehicle's display band at a time. Boxes are returned in the
    /// whole upright picture's coordinates.
    static func read(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, crop: TextBox? = nil) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // displays and signs carry names, not sentences: language correction only "fixes" them into words
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["de-DE", "fr-FR", "it-IT", "en-US"]
        request.minimumTextHeight = crop == nil ? 0.012 : 0.05

        let handler: VNImageRequestHandler
        var region = TextBox(0, 0, 1, 1)
        if let crop {
            let upright = CIImage(cvPixelBuffer: buffer).oriented(orientation)
            let size = upright.extent.size
            region = TextBox(max(0, crop.x), max(0, crop.y), min(1, crop.maxX) - max(0, crop.x), min(1, crop.maxY) - max(0, crop.y))
            guard !region.isEmpty else { return [] }
            // Core Image's origin is bottom-left
            let rect = CGRect(x: region.x * size.width, y: (1 - region.maxY) * size.height, width: region.w * size.width,
                              height: region.h * size.height).integral
            let cut = upright.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            region = TextBox(rect.minX / size.width, 1 - rect.maxY / size.height, rect.width / size.width, rect.height / size.height)
            handler = VNImageRequestHandler(ciImage: cut, options: [:])
        } else {
            handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        }
        try handler.perform([request])
        let observations = request.results ?? []

        /// Vision's normalised rect (bottom-left origin, in the part read) → the whole picture, top-left origin.
        func box(_ r: CGRect) -> TextBox {
            TextBox(region.x + Double(r.minX) * region.w, region.y + (1 - Double(r.maxY)) * region.h,
                    Double(r.width) * region.w, Double(r.height) * region.h)
        }
        return observations.compactMap { o in
            guard let best = o.topCandidates(1).first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let score = Double(best.confidence)
            var words: [SeenText] = []
            var start = best.string.startIndex
            for token in best.string.split(separator: " ", omittingEmptySubsequences: true) {
                guard let range = best.string.range(of: token, range: start..<best.string.endIndex) else { continue }
                start = range.upperBound
                if let r = try? best.boundingBox(for: range)?.boundingBox {
                    words.append(SeenText(text: String(token), box: box(r), score: score))
                }
            }
            return RecognizedLine(line: SeenText(text: text, box: box(o.boundingBox), score: score), words: words)
        }
    }
}
