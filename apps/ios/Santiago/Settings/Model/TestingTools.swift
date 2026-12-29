/// The testing tools of Settings › Developer mode. They are only in the builds for developing; what somebody made with them
/// (trips, walks, a notice) may still be on the iPhone when the app of the App Store comes over such a build, and is left out there.
nonisolated enum TestingTools {
    #if DEBUG
        static let areIn = true
    #else
        static let areIn = false
    #endif
}
