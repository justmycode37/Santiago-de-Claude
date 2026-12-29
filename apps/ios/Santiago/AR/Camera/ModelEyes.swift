import CoreImage
import CoreML
import CoreVideo

/// Opens the AR camera's Core ML models (Resources/Models, made by scripts/convert-ar-models.py) and lets them go some time after the
/// camera has closed.
nonisolated enum EyeModel {
    static func open(_ name: String) throws -> MLModel {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc")
        else { throw CocoaError(.fileNoSuchFile) }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
            config.computeUnits = .cpuOnly
        #else
            config.computeUnits = .all // the Neural Engine, where it can
        #endif
        return try MLModel(contentsOf: url, configuration: config)
    }

    /// Core Image without colour management: the models want the picture's own numbers.
    static func context() -> CIContext {
        CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
    }

    static func buffer(_ side: Int) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(
            nil,
            side,
            side,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
            &out
        )
        return out
    }
}

/// Finds buses, trams and trains in a picture (YOLOX-tiny, as the web app's detector), off the main actor.
actor VehicleDetector {
    static let shared = VehicleDetector()
    private var model: MLModel?
    private var buffer: CVPixelBuffer?
    private let context = EyeModel.context()

    func detect(_ frame: CameraFrame) throws -> [VehicleDetection] {
        let model = try self.model ?? EyeModel.open("VehicleDetector")
        self.model = model
        guard let buffer = buffer ?? EyeModel.buffer(Int(VehicleBoxes.side))
        else { throw CocoaError(.coderInvalidValue) }
        self.buffer = buffer
        // the whole picture at the top left of a grey square
        let side = VehicleBoxes.side, w = frame.size.width, h = frame.size.height, k = min(side / w, side / h)
        let sw = (w * k).rounded(), sh = (h * k).rounded(), square = CGRect(x: 0, y: 0, width: side, height: side)
        let grey = CIImage(color: CIColor(red: 114 / 255, green: 114 / 255, blue: 114 / 255)).cropped(to: square)
        let small = frame.picture.clampedToExtent().transformed(
            by: CGAffineTransform(scaleX: sw / w, y: sh / h),
            highQualityDownsample: true
        )
        .cropped(to: CGRect(x: 0, y: 0, width: sw, height: sh)).transformed(by: CGAffineTransform(
            translationX: 0,
            y: side - sh
        ))
        context.render(small.composited(over: grey), to: buffer, bounds: square, colorSpace: nil)
        let out = try model
            .prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]))
        guard let boxes = out.featureValue(for: "boxes")?.multiArrayValue else { throw CocoaError(.coderInvalidValue) }
        let rows = MLShapedArray<Float>(converting: boxes).scalars
        return rows.withUnsafeBufferPointer { VehicleBoxes.decode($0, width: w, height: h) }
    }

    func release() {
        model = nil; buffer = nil
    }
}

/// Reads text, one picture at a time, off the main actor.
actor SignReader {
    static let shared = SignReader()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var grid = [UInt8](repeating: 0, count: 160 * 640)

    /// nil: the picture is too blurred to read (only asked of the moving camera).
    func read(_ frame: CameraFrame, region: TextBox? = nil, settings: TextRecognizer.Settings,
              sharpOnly: Bool = false) throws -> [SeenText]?
    {
        if sharpOnly, sharpness(frame.picture) < Self.sharpEnough { return nil }
        return try TextRecognizer.read(frame.picture, region: region, settings: settings, context: context)
    }

    static let sharpEnough = 30.0

    /// How much the brightness changes from point to point, on a picture 160 points wide: the variance of its Laplacian
    /// (apps/web/src/stopvision.ts `sharpness`).
    private func sharpness(_ p: CIImage) -> Double {
        let w = 160, h = min(640, Int((160 * p.extent.height / p.extent.width).rounded()))
        guard h > 2 else { return 0 }
        let small = p.transformed(by: CGAffineTransform(
            scaleX: Double(w) / p.extent.width,
            y: Double(h) / p.extent.height
        ))
        grid.withUnsafeMutableBytes {
            context.render(
                small,
                toBitmap: $0.baseAddress!,
                rowBytes: w,
                bounds: CGRect(x: 0, y: 0, width: w, height: h),
                format: .L8,
                colorSpace: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)
            )
        }
        var sum = 0.0, squares = 0.0, n = 0.0
        for y in stride(from: 1, to: h - 1, by: 2) {
            for x in stride(from: 1, to: w - 1, by: 2) {
                let i = y * w + x
                let l = 4 * Double(grid[i]) - Double(grid[i - 1]) - Double(grid[i + 1]) - Double(grid[i - w]) -
                    Double(grid[i + w])
                sum += l; squares += l * l; n += 1
            }
        }
        return n > 0 ? squares / n - (sum / n) * (sum / n) : 0
    }
}

/// A picture's fingerprint, to compare with the reference photos of the stops (DINOv2, as the web app's Scan), off the main actor.
actor PhotoReader {
    static let shared = PhotoReader()
    private static let side = 224
    private var model: MLModel?
    private var buffer: CVPixelBuffer?
    private let context = EyeModel.context()

    /// 128 numbers of length 1.
    func fingerprint(_ frame: CameraFrame) throws -> [Float] {
        let model = try self.model ?? EyeModel.open("StopPhotos")
        self.model = model
        guard let buffer = buffer ?? EyeModel.buffer(Self.side) else { throw CocoaError(.coderInvalidValue) }
        self.buffer = buffer
        // the middle square of it
        let w = frame.size.width, h = frame.size.height, s = min(w, h), k = Double(Self.side) / s
        let square = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        let small = frame.picture.cropped(to: CGRect(x: (w - s) / 2, y: (h - s) / 2, width: s, height: s))
            .transformed(by: CGAffineTransform(translationX: -(w - s) / 2, y: -(h - s) / 2)).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true).cropped(to: square)
        context.render(small, to: buffer, bounds: square, colorSpace: nil)
        let out = try model
            .prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]))
        guard let v = out.featureValue(for: "descriptor")?.multiArrayValue else { throw CocoaError(.coderInvalidValue) }
        return MLShapedArray<Float>(converting: v).scalars
    }

    func release() {
        model = nil; buffer = nil
    }
}
