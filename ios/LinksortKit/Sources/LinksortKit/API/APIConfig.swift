import Foundation

/// Central configuration shared by the app and its extensions.
public enum LinksortConfig {
    /// Production origin. Override with `LinksortConfig.baseURLOverride` (persisted in
    /// the shared app group) or the `LINKSORT_BASE_URL` environment variable, e.g.
    /// `http://localhost:8080` when running the backend locally via `docker compose up`.
    public static let productionBaseURL = URL(string: "https://linksort.com")!

    /// App group shared by the app, the Share Extension and the Safari extension.
    public static let appGroupIdentifier = "group.com.linksort"

    /// Keychain access group (prefixed by the team identifier at runtime).
    public static let keychainAccessGroup = "894WNW97KQ.com.linksort.Linksort"

    /// URL scheme registered by the app.
    public static let urlScheme = "linksort"
    public static let oauthCallbackURL = URL(string: "linksort://oauth-callback")!

    public static let feedbackURL = URL(string: "https://linksort.canny.io/feedback")!
    public static let blogURL = URL(string: "https://linksort.com/blog")!
    public static let docsURL = URL(string: "https://linksort.com/docs/index.html")!
    public static let termsURL = URL(string: "https://linksort.com/terms")!
    public static let privacyURL = URL(string: "https://linksort.com/privacy")!
    public static let rssURL = URL(string: "https://linksort.com/rss.xml")!
    public static let chromeStoreURL = URL(string: "https://chrome.google.com/webstore/detail/linksort/kihaljlbpfihdkajmmkmlkpjpipcabcn")!
    public static let firefoxStoreURL = URL(string: "https://addons.mozilla.org/en-US/firefox/addon/linksort/")!
    public static let safariBlogURL = URL(string: "https://linksort.com/blog/safari")!

    private static let overrideKey = "LinksortBaseURLOverride"

    /// Shared defaults (app group) with a fallback to standard defaults.
    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    /// A user-set base URL override, persisted in the shared app group.
    public static var baseURLOverride: URL? {
        get {
            if let env = ProcessInfo.processInfo.environment["LINKSORT_BASE_URL"], let url = URL(string: env) {
                return url
            }
            guard let raw = sharedDefaults.string(forKey: overrideKey), let url = URL(string: raw) else { return nil }
            return url
        }
        set {
            if let newValue {
                sharedDefaults.set(newValue.absoluteString, forKey: overrideKey)
            } else {
                sharedDefaults.removeObject(forKey: overrideKey)
            }
        }
    }

    /// The effective API origin.
    public static var baseURL: URL {
        baseURLOverride ?? productionBaseURL
    }

    /// OAuth web sign-in form URL (fallback flow).
    public static var oauthURL: URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("oauth"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "redirect_uri", value: oauthCallbackURL.absoluteString)]
        return comps.url!
    }
}
