#if DEBUG
    import Foundation

    /// Developer mode of a debug build: what the camera told the vehicle tracker in the last ten seconds, as the web app's `ar-capture/1` file, so that a
    /// surprise in the street becomes a replay test (docs/ar-field-test.md, tools/ar-replays). No pictures are kept.
    final class ARRecorder {
        private var ride: RideToBoard?
        private var log: [[String: Any]] = []
        private var lastBoard: [String: Any]?
        private static let keepS = 10.0

        func begin(_ r: RideToBoard) {
            (ride, log, lastBoard) = (r, [], nil)
        }

        private func note(_ at: Double, _ type: String, _ more: [String: Any]) {
            log.append(more.merging(["at": at, "type": type]) { a, _ in a })
            log.removeAll { ($0["at"] as? Double ?? 0) < at - Self.keepS }
        }

        private func box(_ b: TextBox) -> [Double] {
            [b.x, b.y, b.w, b.h]
        }

        func detections(_ d: [VehicleDetection], at: Double, shift: (dx: Double, dy: Double, pan: Double)?) {
            note(at, "detections", ["dets": d.map { ["box": box($0.box), "score": $0.score] as [String: Any] },
                                    "shift": shift.map { ["dx": $0.dx, "dy": $0.dy] as Any } ?? NSNull(),
                                    "pan": shift?.pan as Any? ?? NSNull()])
        }

        func words(_ t: [SeenText], capturedAt: Double, now: Double) {
            note(
                now,
                "words",
                [
                    "capturedAt": capturedAt,
                    "texts": t.map { ["text": $0.text, "box": box($0.box), "score": $0.score] as [String: Any] }
                ]
            )
        }

        func board(_ b: VehicleBoard) {
            let entries = b.entries.map { e -> [String: Any] in
                var o: [String: Any] = [
                    "line": e.line,
                    "headsign": e.headsign,
                    "pickup": e.pickup,
                    "cancelled": e.cancelled,
                    "live": e.live
                ]
                o["tripId"] = e.tripID
                o["serviceDate"] = e.serviceDate
                o["quayId"] = e.quayID
                o["quayLabel"] = e.quayLabel
                o["etaS"] = e.etaS
                o["dep"] = e.dep ?? NSNull()
                o["servesTo"] = e.servesTo
                o["state"] = e.state.map { $0 == .approaching ? "approaching" : $0 == .atStop ? "at-stop" : "departed" }
                if !e.vias.isEmpty { o["vias"] = e.vias }
                return o
            }
            let board: [String: Any] = ["at": b.at, "complete": b.complete, "entries": entries]
            lastBoard = ["at": b.at, "type": "board", "board": board]
            note(b.at, "board", ["board": board])
        }

        func boardFailed(_ at: Double) {
            note(at, "board_failed", [:])
        }

        func file(now: Double, labels: [VehicleLabel], banner: String?) -> URL? {
            guard let r = ride, !log.isEmpty else { return nil }
            var want: [String: Any] = ["line": r.line, "destination": r.destination, "stopsBefore": r.stopsBefore]
            want["mode"] = r.mode
            want["tripId"] = r.tripID
            want["serviceDate"] = r.serviceDate
            want["quayId"] = r.quayID
            want["quayLabel"] = r.quayLabel
            want["dep"] = r.dep
            if !r.vias.isEmpty { want["vias"] = r.vias }
            // the board the labels went by comes first, even when it is older
            let first = lastBoard.map { b in log.contains { $0["type"] as? String == "board" } ? [] : [b] } ?? []
            let out: [String: Any] = [
                "format": "ar-capture/1",
                "savedAt": now,
                "ua": "Santiago for iPhone",
                "ride": want,
                "phase": "board",
                "log": first + log,
                "labels": labels.map { [
                    "track": $0.track,
                    "box": box($0.box),
                    "kind": $0.kind.rawValue,
                    "text": $0.text,
                    "reason": $0.reason
                ] as [String: Any] },
                "banner": banner ?? NSNull()
            ]
            let stamp = AppClock.now.formatted(.iso8601.dateSeparator(.dash).timeSeparator(.omitted))
            let url = FileManager.default.temporaryDirectory.appending(path: "ar-capture-\(stamp).json")
            guard let data = try? JSONSerialization.data(withJSONObject: out),
                  (try? data.write(to: url)) != nil else { return nil }
            return url
        }
    }
#endif
