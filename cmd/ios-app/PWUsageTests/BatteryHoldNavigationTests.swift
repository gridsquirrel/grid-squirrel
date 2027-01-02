import Foundation
@testable import PWUsage
import SwiftUI
import Testing
import UIKit

@MainActor
@Suite("Battery hold navigation", .serialized)
struct BatteryHoldNavigationTests {
    @Test("The control's icon is a system symbol that exists")
    func controlSymbolIsSystemSymbol() {
        // The control ships a system symbol (see the README on custom glyphs). A
        // misspelled or unavailable system name renders blank with no error.
        #expect(UIImage(systemName: BatteryHoldControlIdentity.symbolName) != nil)
    }

    @Test("The control targets only this install's registered scheme")
    func controlScheme() throws {
        let types = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let release = Brand.legacyURLScheme
        let debug = release + "-debug"
        let isDebugApp = Bundle.main.bundleIdentifier?.hasSuffix(".debug") == true
        let expected = isDebugApp ? debug : release
        let other = isDebugApp ? release : debug
        #expect(schemes == [expected])
        #expect(BatteryHoldLink.url(siteID: "home").scheme == expected)
        #expect(DashboardLink.url.scheme == expected)
        let foreign = try #require(URL(string: "\(other)://battery-hold?site=home"))
        #expect(BatteryHoldLink.siteID(from: foreign) == nil)
    }

    @Test("The app navigation intent only queues its explicit site")
    func intentRouting() async throws {
        let intent = OpenBatteryHoldIntent(site: .init(id: "site-2", name: "Second home"))
        #expect(intent.destinationURL == BatteryHoldLink.url(siteID: "site-2"))
    }
}
