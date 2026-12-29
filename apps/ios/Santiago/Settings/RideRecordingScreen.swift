import SwiftUI

/// Settings › Ride recording: only where somebody tests the app (`RideKeeping.isOffered`).
struct RideRecordingScreen: View {
    @State private var recorder = RideRecorder.shared

    var body: some View {
        GroupedList {
            Section {
                SettingToggle(
                    title: "Record my rides",
                    symbol: "record.circle",
                    isOn: Binding(get: { recorder.isWanted }, set: { recorder.turn($0) })
                )
            } footer: {
                Text(
                    "For testing how the app finds the vehicle you are in. It notes where you are, which vehicles are near and what the app made of it, while the app is open or you follow a journey. A recording ends 10 minutes after the ride, or after 4 hours. In TestFlight’s versions the next one begins when you open the app again, until you turn this off."
                )
            }
            Section {
                ForEach(recorder.files) { f in row(f) }
                if recorder.files.isEmpty { Text("No recordings").foregroundStyle(.secondary) }
            } header: { Text("Recordings") } footer: {
                Text(
                    "A recording holds the exact way you travelled, and when. It stays on this iPhone, in no backup, unless you share it. After 7 days it is deleted the next time you open the app."
                )
            }
            if !recorder.files.isEmpty {
                Section {
                    Button("Delete all recordings", role: .destructive) { recorder.deleteAll(); Haptics.play(.success) }
                }
            }
        }
        .navigationTitle(Text("Ride recording"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { recorder.clean() }
    }

    @ViewBuilder private func row(_ f: RideRecorder.Kept) -> some View {
        let name = Text(f.began, format: .dateTime.weekday().day().month().hour().minute())
        let size = Text(Int64(f.bytes), format: .byteCount(style: .file))
        // (the one that is being written is not shared yet)
        if recorder.isOn, f == recorder.files.first {
            LabeledContent { Text("Recording").foregroundStyle(.secondary) } label: { name }
        } else {
            ShareLink(item: f.url) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) { name; size.font(.footnote).foregroundStyle(.secondary) }
                    Spacer()
                    Image(systemName: "square.and.arrow.up")
                }
            }
            .tint(.primary)
            .swipeActions { Button("Delete", role: .destructive) { recorder.delete(f) } }
        }
    }
}

extension RideRecorder {
    /// Whether Settings has its row.
    static func isOffered() async -> Bool {
        let origin = await origin()
        shared.goes(with: origin)
        return RideKeeping.isOffered(origin)
    }
}

/// The chip over every page while a ride is recorded: a tap goes to where it is turned off.
struct RideRecordingChip: View {
    @State private var recorder = RideRecorder.shared
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if recorder.isOn {
                Button { app.openSettings(at: .rideRecording) } label: {
                    Label("Recording ride", systemImage: "record.circle").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.glass)
                .padding(.top, 4)
            }
        }
        .animation(.default, value: recorder.isOn)
    }
}
