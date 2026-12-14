import Foundation

extension SyncedTab {
    /// The one rule for which tabs reach the phone: only web pages it can open
    /// (http/https with a host). Finder windows (`file://`), local app views,
    /// `about:`/`chrome://` pages and the like are useless on iPhone.
    /// The Mac uses it to decide what to publish; the phone uses it to drop
    /// records an older Mac build already put in iCloud.
    public static func isOpenableOnPhone(url: String) -> Bool {
        guard let components = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return false }
        return true
    }

    public var isOpenableOnPhone: Bool { Self.isOpenableOnPhone(url: url) }
}
