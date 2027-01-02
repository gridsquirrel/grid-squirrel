import AppIntents
import Foundation
import PWUsageCore

enum BatteryHoldControlIdentity {
    static let kind = "fm.rodeo.pwusage.battery-hold"
    /// A custom glyph rendered blank in device Control Center; see the README,
    /// including its restart requirement, before swapping this out.
    static let symbolName = "bolt.batteryblock"
}

/// Routing only: this intent performs no network requests or reserve writes.
struct OpenBatteryHoldIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Battery Saver"
    static let openAppWhenRun = true

    @Parameter(title: "Site") var target: BatteryHoldControlSite

    init() {}
    init(site: BatteryHoldControlSite) { target = site }

    var destinationURL: URL { BatteryHoldLink.url(siteID: target.id) }

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        return .result(opensIntent: OpenURLIntent(destinationURL))
    }
}

/// Both the widget and its containing app must use the same build's scheme.
enum NavigationScheme {
    static let current: String = {
        guard let scheme = Bundle.main.object(forInfoDictionaryKey: "NavigationScheme") as? String,
              !scheme.isEmpty else { preconditionFailure("Missing navigation scheme") }
        return scheme
    }()
}

enum BatteryHoldLink {
    private static let link = BatterySaverLink(scheme: NavigationScheme.current)
    static func url(siteID: String) -> URL { link.url(siteID: siteID) }
    static func siteID(from url: URL) -> String? { link.siteID(from: url) }
}

enum DashboardLink {
    static let url: URL = {
        guard let url = URL(string: "\(NavigationScheme.current)://dashboard") else {
            preconditionFailure("Invalid dashboard URL")
        }
        return url
    }()
}
