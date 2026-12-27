#if os(iOS)
    import Foundation

    /// Code that compiles for iOS alone. swift test builds for the runner's
    /// own platform and skips it, so the macOS job's iOS Simulator build is
    /// the one run that compiles it.
    public enum BackgroundGreeting {
        /// Asks iOS for time to finish the greeting after the app leaves the
        /// foreground, and runs it unless that time has already run out.
        public static func finish(_ greeting: Greeting, then deliver: @escaping @Sendable (String) -> Void) {
            let text = greeting.text
            ProcessInfo.processInfo.performExpiringActivity(withReason: "Finish the greeting") { expired in
                if !expired {
                    deliver(text)
                }
            }
        }
    }
#endif
