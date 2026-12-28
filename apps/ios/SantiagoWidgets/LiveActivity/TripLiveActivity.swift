import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The followed journey on the Lock Screen, in StandBy, in the Dynamic Island, on the watch and in CarPlay. What it looks like is in
/// `SantiagoShared/Views/TripViews.swift`, what it says in the app's `TripNowMaker`.
struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            TripBanner(now: context.state, words: context.attributes.words, isStale: context.isStale)
        } dynamicIsland: { context in
            let now = context.state, words = context.attributes.words,
                hasSides = now.tone != .trouble && now.tone != .arrived
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if hasSides { TripWhat(now: now, words: words, side: .what).padding(
                        .leading,
                        6
                    ).padding(.top, 4) }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if hasSides { TripWhat(now: now, words: words, side: .when).padding(
                        .trailing,
                        6
                    ).padding(.top, 4) }
                }
                DynamicIslandExpandedRegion(.bottom) { TripIslandFoot(now: now, words: words, isStale: context.isStale)
                }
            } compactLeading: {
                TripIslandSign(now: now).padding(.leading, 2)
            } compactTrailing: {
                TripIslandClock(now: now, words: words, isStale: context.isStale)
            } minimal: {
                TripIslandSign(now: now, isMinimal: true)
            }
            .keylineTint(now.isNow == true ? Palette.accent : nil)
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct TripBanner: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool

    @Environment(\.activityFamily) private var family

    var body: some View {
        Group {
            if family == .small { TripSmallCard(now: now, words: words, isStale: isStale) } else { TripLockCard(
                now: now,
                words: words,
                isStale: isStale
            ) }
        }
        // (iOS lets the wallpaper through its own tint)
        .background(TripGround.color)
        .activityBackgroundTint(TripGround.color)
        .activitySystemActionForegroundColor(.white)
    }
}
