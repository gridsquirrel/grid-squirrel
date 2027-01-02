import Foundation

/// Both targets supply the scheme registered by this installation.
public struct BatterySaverLink: Sendable {
    public let scheme: String

    public init(scheme: String) { self.scheme = scheme }

    public func url(siteID: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "battery-hold"
        parts.queryItems = [URLQueryItem(name: "site", value: siteID)]
        // The app provides its registered scheme and URLComponents encodes the query
        // value, so these components always form a URL.
        guard let url = parts.url else {
            preconditionFailure("Battery hold link components must form a URL")
        }
        return url
    }

    public func siteID(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "battery-hold",
              url.path.isEmpty, url.fragment == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.count == 1,
              items[0].name == "site", let id = items[0].value,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }
}
