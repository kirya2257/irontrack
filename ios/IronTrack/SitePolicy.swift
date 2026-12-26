import UIKit

/// Single source of truth for what stays inside the app and what opens in Safari / another app.
enum SitePolicy {
    static let startURL = URL(string: "https://irontrack-bq1.pages.dev/")!

    /// The app itself plus every host its sign-in flows (and login widgets) pass through.
    /// Everything else opens outside the app.
    static let allowedHosts: [String] = [
        "irontrack-bq1.pages.dev",
        "pages.dev",
        "accounts.google.com",      // Google OAuth
        "google.com",
        "googleusercontent.com",
        "yandex.ru",                // Yandex OAuth
        "yandex.com",
        "ya.ru",
        "vk.com",                   // VK ID
        "vk.ru",
        "vk.me",
        "id.vk.com",
        "appleid.apple.com",        // Sign in with Apple
        "telegram.org",             // Telegram Login Widget (oauth.telegram.org)
    ]

    static let darkBackground = UIColor(red: 4.0 / 255.0, green: 10.0 / 255.0, blue: 28.0 / 255.0, alpha: 1)
    static let lightBackground = UIColor(red: 243.0 / 255.0, green: 247.0 / 255.0, blue: 255.0 / 255.0, alpha: 1)
    static let accentColor = UIColor(red: 61.0 / 255.0, green: 123.0 / 255.0, blue: 255.0 / 255.0, alpha: 1)
    static let hotColor = UIColor(red: 255.0 / 255.0, green: 122.0 / 255.0, blue: 26.0 / 255.0, alpha: 1)

    /// `true` for pages that belong to IronTrack or to one of its sign-in providers.
    static func isInternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        let host = url.host?.lowercased() ?? ""
        guard !host.isEmpty else { return false }
        return allowedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Schemes WebKit handles by itself (inline frames, blobs, generated documents).
    static func isPassThroughScheme(_ scheme: String) -> Bool {
        scheme == "about" || scheme == "blob" || scheme == "data" || scheme == "javascript"
    }
}
