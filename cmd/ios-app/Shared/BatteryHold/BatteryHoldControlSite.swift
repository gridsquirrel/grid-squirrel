import AppIntents
import Foundation
import PWUsageCore

struct BatteryHoldControlSite: AppEntity, Codable, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Site"
    static let defaultQuery = BatteryHoldControlSiteQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct BatteryHoldControlSiteQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [BatteryHoldControlSite] {
        let sites = BatteryHoldControlSiteStore.authorizedSites()
        // Retain saved identifiers after logout/removal so a tap reaches the app's
        // sign-in/access checks instead of silently substituting another site.
        return identifiers.map { id in
            sites.first(where: { $0.id == id }) ?? BatteryHoldControlSite(id: id, name: "Saved site")
        }
    }
    func suggestedEntities() async throws -> [BatteryHoldControlSite] {
        BatteryHoldControlSiteStore.authorizedSites()
    }
}

/// Noncredential picker metadata. Only the app writes; no extension networking.
typealias BatteryHoldControlSiteStore = BatterySaverSiteFile

extension BatterySaverSiteFile {
    static func shared() -> Self? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PWUSAGE_APP_GROUP") as? String,
              let directory = FileManager.default.containerURL(
                  forSecurityApplicationGroupIdentifier: group) else { return nil }
        return Self(fileURL: directory.appendingPathComponent("battery-hold-control-sites.json"),
                    protection: .completeFileProtectionUntilFirstUserAuthentication)
    }
    static func authorizedSites() -> [BatteryHoldControlSite] {
        guard let access = OfflineAccessFile.shared?.read() else { return [] }
        return shared()?.load().compactMap { site in
            guard access.permits(site.id, at: Date()) else { return nil }
            return BatteryHoldControlSite(id: site.id, name: site.name)
        } ?? []
    }
}
