import Foundation

/// Rules for which updates the app offers and where it looks for them.
/// Kept free of Sparkle and UI so it can be unit-tested.
public enum UpdatePolicy {
    /// UserDefaults key of the "Include pre-releases" toggle.
    public static let betaDefaultsKey = "DBGramIncludePreReleases"
    /// Sparkle channel name used by `sparkle:channel` in pre-release appcast items.
    public static let betaChannel = "beta"
    /// Environment variable that overrides the appcast URL (development builds only).
    public static let feedEnvironmentKey = "DBGRAM_FEED_URL"

    /// Channels to accept besides the default (stable) one.
    public static func allowedChannels(includePreReleases: Bool) -> Set<String> {
        includePreReleases ? [betaChannel] : []
    }

    /// The feed URL to use instead of `SUFeedURL`, or nil to keep the one from Info.plist.
    /// Honoured only when `isDevelopmentBuild`, so a shipped app cannot be redirected by its environment.
    public static func feedOverride(environment: [String: String], isDevelopmentBuild: Bool) -> String? {
        guard isDevelopmentBuild,
              let value = environment[feedEnvironmentKey]?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty, let url = URL(string: value), url.scheme != nil else { return nil }
        return value
    }
}
