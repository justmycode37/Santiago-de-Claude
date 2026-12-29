import MetricKit
import SwiftUI

extension CrashShelf {
    nonisolated static let own: CrashShelf = {
        #if DEBUG
            // (for a picture of the row: `-santiago.crash YES`)
            if UserDefaults.standard.bool(forKey: "santiago.crash") {
                let sample = CrashShelf(folder: URL.temporaryDirectory.appending(
                    path: "crash-sample",
                    directoryHint: .isDirectory
                ))
                sample.keep(Data(#"{"crashDiagnostics":[]}"#.utf8), .crash, at: .now)
                return sample
            }
        #endif
        return CrashShelf(folder: URL.applicationSupportDirectory.appending(
            path: "Crashes",
            directoryHint: .isDirectory
        ))
    }()
}

/// Hears from iOS how the app ended: of a crash at the next start, of the other ends about once a day. It keeps that on the iPhone and sends nothing.
nonisolated final class CrashListener: NSObject, MXMetricManagerSubscriber {
    private let shelf: CrashShelf

    init(_ shelf: CrashShelf = .own) {
        self.shelf = shelf
        super.init()
    }

    static let shared = CrashListener()
    func listen() {
        MXMetricManager.shared.add(self)
    }

    // (on a thread of the system's)
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            let kind: CrashShelf.Kind? = p.crashDiagnostics?.isEmpty == false ? .crash : p.hangDiagnostics?
                .isEmpty == false ? .hang : nil
            if let kind { shelf.keep(p.jsonRepresentation(), kind, at: p.timeStampEnd) }
        }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            guard let ends = p.applicationExitMetrics?.jsonRepresentation(),
                  CrashShelf.isUnusual(ends) else { continue }
            var all: [String: Any] = [
                "version": p.latestApplicationVersion,
                "until": p.timeStampEnd.formatted(.iso8601)
            ]
            all["ends"] = try? JSONSerialization.jsonObject(with: ends)
            all["memory"] = (p.memoryMetrics?.jsonRepresentation())
                .flatMap { try? JSONSerialization.jsonObject(with: $0) }
            if let json = try? JSONSerialization.data(withJSONObject: all, options: .sortedKeys) { shelf.keep(
                json,
                .ends,
                at: p.timeStampEnd
            ) }
        }
    }
}

/// The file somebody shares.
nonisolated struct CrashReport: Transferable {
    /// What the map's diary says, too: the memory it needed.
    var map: String?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { r in
            let file = URL.temporaryDirectory.appending(path: "santiago-crash-report.json")
            try CrashShelf.own.report([WorldDiary.app] + [r.map].compactMap(\.self)).write(to: file, options: .atomic)
            return SentTransferredFile(file)
        }
    }
}

struct CrashRow: View {
    var map: String?

    var body: some View {
        ShareLink(item: CrashReport(map: map), preview: SharePreview(Text("Share crash report"))) {
            SettingLabel(
                title: "Share crash report",
                note: "iOS noted on this iPhone how the app closed unexpectedly. Nobody gets it unless you send it.",
                symbol: "square.and.arrow.up"
            )
        }
        .tint(.primary)
    }
}
