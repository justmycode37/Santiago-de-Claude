#if canImport(KanteEngine)
    import KanteEngine
    import QuartzCore
    import UIKit

    /// The map's engine (docs/map-engine.md) in a view. All that is decided about the map is decided in Rust. Here it gets what only
    /// iOS has: a layer, fingers, files from the network, and the time of the next frame.
    final class MapEngineView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }

        /// The names and the layers' marks (docs/map-engine.md, "Two surfaces"): to be laid over what else is drawn on the ground.
        let above = Signs()
        final class Signs: UIView {
            override class var layerClass: AnyClass { CAMetalLayer.self }
        }

        /// A tap, in points of this view.
        var onTap: (CGPoint) -> Void = { _ in }
        /// The camera has moved.
        var onLook: (KanteMapView) -> Void = { _ in }

        var onTilt: (Bool) -> Void = { _ in }
        var onPicture: (PictureWatch.Tile, Bool?) -> Void = { _, _ in }
        var onReady: () -> Void = {}
        private var ready = false
        private var map: OpaquePointer?
        private var pending: [String: String] = [:]
        private var style: String
        private(set) var look: KanteMapView
        private var link: CADisplayLink?
        private var loads: [UInt32: Task<Void, Never>] = [:]
        /// The number the engine knows each finger by.
        private var fingers: [ObjectIdentifier: Int64] = [:], last: Int64 = 0
        /// This device cannot draw it: not tried again with each layout.
        private var hasFailed = false

        init(style: String, look: KanteMapView) {
            (self.style, self.look) = (style, look)
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isOpaque = true
            above.isOpaque = false
            above.isUserInteractionEnabled = false
            // (marks and names stand on the land where the map is tilted)
            update(channel: "land", json: "true")
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("made in code only")
        }

        isolated deinit {
            link?.invalidate()
            loads.values.forEach { $0.cancel() }
            kante_map_free(map)
        }

        // MARK: The layer

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !isHidden, bounds.width > 0, bounds.height > 0, window != nil, !hasFailed else { return }
            let ratio = traitCollection.displayScale, surface = layer as! CAMetalLayer
            surface.contentsScale = ratio
            if let map {
                kante_map_resize(map, bounds.width, bounds.height, ratio)
            } else {
                map = kante_map_new(
                    Unmanaged.passUnretained(surface).toOpaque(),
                    bounds.width,
                    bounds.height,
                    ratio,
                    style,
                    look
                )
                hasFailed = map == nil
                if map != nil, above.superview != nil {
                    above.layer.contentsScale = ratio
                    _ = kante_map_show_above(map, Unmanaged.passUnretained(above.layer).toOpaque())
                }
                for (channel, json) in pending { _ = kante_map_update(map, channel, json) }
                pending.removeAll()
                kante_map_calm(map, UIAccessibility.isReduceMotionEnabled)
            }
            // (now, not with the next frame: until then the old picture would be stretched)
            step(to: CACurrentMediaTime())
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                link?.invalidate()
                link = nil
                return
            }
            // (weak: a link keeps its target)
            let l = CADisplayLink(target: Beat { [weak self] in self?.step(to: $0) }, selector: #selector(Beat.fire))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
            setNeedsLayout()
        }

        private final class Beat: NSObject {
            private let does: (Double) -> Void
            init(_ does: @escaping (Double) -> Void) {
                self.does = does
            }
            @objc func fire(_ link: CADisplayLink) {
                does(link.targetTimestamp)
            }
        }

        // MARK: Frames

        override var isHidden: Bool {
            didSet {
                above.isHidden = isHidden
                if isHidden { link?.isPaused = true } else { setNeedsLayout(); wake() }
            }
        }

        private func wake() {
            if !isHidden { link?.isPaused = false }
        }

        private func step(to now: Double) {
            guard let map else { return }
            let again = kante_map_frame(map, now)
            link?.isPaused = !again
            fetch()
            var x = 0.0, y = 0.0
            while case let what = kante_map_event(map, &x, &y), what != 0 {
                if what == 1 { onTap(CGPoint(x: x, y: y)) }
                if what == 3 || what == 4 { onTilt(what == 4) }
            }
            if !ready, !again, loads.isEmpty { ready = true; onReady() }
            let v = kante_map_view(map)
            if v.lon != look.lon || v.lat != look.lat || v.zoom != look.zoom || v.bearing != look.bearing || v
                .pitch != look.pitch
            {
                look = v
                onLook(v)
            }
        }

        // MARK: Files

        private func fetch() {
            var id: UInt32 = 0
            var address: UnsafePointer<CChar>?
            while case let what = kante_map_ask(map, &id, &address), what != 0 {
                if what == 2 {
                    loads.removeValue(forKey: id)?.cancel()
                } else if let address, let url = URL(string: String(cString: address)) {
                    load(url, for: id)
                } else {
                    kante_map_answer(map, id, nil, 0, false)
                }
            }
        }

        private func load(_ url: URL, for id: UInt32) {
            let parts = url.deletingPathExtension().pathComponents.suffix(3).compactMap(Int.init)
            let tile = url.pathExtension == "jpeg" && parts.count == 3 ?
                PictureWatch.Tile(x: parts[1], y: parts[2], z: parts[0]) : nil
            if let tile { onPicture(tile, nil) }
            loads[id] = Task { [weak self] in
                var file: Data?, hasFailed = false
                do {
                    let (data, answer) = try await URLSession.shared.data(from: url)
                    // (a file of the app's own has no status: it is there, or reading it throws)
                    let status = url.isFileURL ? 200 : (answer as? HTTPURLResponse)?.statusCode ?? 0
                    if (200 ..< 300).contains(status), status != 204 { file = data }
                    hasFailed = status >= 500 || status == 429
                } catch {
                    hasFailed = !url.isFileURL
                }
                guard !Task.isCancelled else { return }
                if let tile { self?.onPicture(tile, file != nil) }
                self?.answer(id, file, hasFailed: hasFailed)
                // (it is asked for again some seconds later, which a map at rest would not notice)
                if hasFailed {
                    try? await Task.sleep(for: .seconds(3))
                    self?.wake()
                }
            }
        }

        private func answer(_ id: UInt32, _ file: Data?, hasFailed: Bool) {
            guard loads.removeValue(forKey: id) != nil else { return }
            if let file {
                file.withUnsafeBytes { b in
                    // (an empty file has no address, and is there all the same)
                    var none: UInt8 = 0
                    let bytes = b.bindMemory(to: UInt8.self).baseAddress
                    withUnsafePointer(to: &none) { kante_map_answer(map, id, bytes ?? $0, b.count, false) }
                }
            } else {
                kante_map_answer(map, id, nil, 0, hasFailed)
            }
            wake()
        }

        // MARK: What it is told

        override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent?) {
            for t in touches {
                last += 1
                fingers[ObjectIdentifier(t)] = last
                tell(0, t)
            }
        }
        override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent?) {
            touches.forEach { tell(1, $0) }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent?) {
            for t in touches {
                tell(2, t)
                fingers.removeValue(forKey: ObjectIdentifier(t))
            }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent?) {
            touches.first.map { tell(3, $0) }
            fingers.removeAll()
        }
        private func tell(_ what: Int32, _ touch: UITouch) {
            guard let finger = fingers[ObjectIdentifier(touch)] else { return }
            let p = touch.preciseLocation(in: self)
            kante_map_finger(map, what, finger, p.x, p.y, touch.timestamp)
            wake()
        }

        func update(channel: String, json: String) {
            guard let map else { pending[channel] = json; return }
            if kante_map_update(map, channel, json) { wake() }
        }

        func hit(channel: String, at point: CGPoint) -> String? {
            guard let map, let value = kante_map_hit(map, channel, point.x, point.y) else { return nil }
            return String(cString: value)
        }

        func cancelFingers() {
            fingers.removeAll()
            kante_map_finger(map, 3, 0, 0, 0, CACurrentMediaTime())
        }

        /// Another ground covers the engine's wholly, or other names stand in place of its own.
        func hide(ground: Bool, names: Bool) {
            update(channel: "hides", json: "[\(ground), \(names)]")
        }

        private var lastViewport = ""
        func viewport(_ edges: UIEdgeInsets, rotate: Bool) {
            let options = "[[\(edges.left), \(edges.top), \(edges.right), \(edges.bottom)], \(rotate)]"
            guard options != lastViewport else { return }
            lastViewport = options
            update(channel: "viewport", json: options)
        }

        func show(style: String) {
            guard style != self.style else { return }
            ready = false
            self.style = style
            _ = kante_map_style(map, style)
            wake()
        }

        /// - Parameter seconds: 0: at once
        func go(to look: KanteMapView, in seconds: Double = 0) {
            if map == nil { self.look = look }
            kante_map_go(map, look, seconds)
            wake()
        }

        func tilt(_ on: Bool) {
            kante_map_tilt(map, on)
            wake()
        }
    }
#endif
