import Foundation
import PWUsageBatterySaver
import Testing

struct BatterySaverNavigationTests {
    private let link = BatterySaverLink(scheme: "sample")

    @Test("Site identifiers round trip without changing their meaning")
    func links() throws {
        for id in ["site-2", "a/b?c=d&e", "a space", "家"] {
            #expect(link.siteID(from: link.url(siteID: id)) == id)
        }
        let fragment = try #require(URL(string: "\(link.scheme)://battery-hold?site=a#other"))
        #expect(link.siteID(from: fragment) == nil)
    }

    @Test(arguments: [
        "other://battery-hold?site=home", "sample://dashboard?site=home",
        "sample://battery-hold/path?site=home", "sample://battery-hold?site=one&site=two",
        "sample://battery-hold?site=%20", "sample://battery-hold?site", "sample://battery-hold?other=home"
    ])
    func invalidDestination(_ value: String) throws {
        let url = try #require(URL(string: value))
        #expect(link.siteID(from: url) == nil)
    }

    @Test func readsExistingPickerFileAndRejectsCorruption() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = BatterySaverSiteFile(fileURL: url)
        try Data(#"[{"id":"site-1","name":"Home"}]"#.utf8).write(to: url)
        #expect(file.load() == [.init(id: "site-1", name: "Home")])
        try Data("[".utf8).write(to: url)
        #expect(file.load().isEmpty)
    }

    @Test("Picker metadata replaces removed sites and clears on logout")
    func pickerStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BatterySaverSiteFile(fileURL: directory.appendingPathComponent("sites.json"))
        #expect(store.load().isEmpty)
        store.save([.init(id: "site-1", name: "Home"), .init(id: "site-2", name: "Cabin")])
        #expect(store.load().count == 2)
        store.save([.init(id: "site-2", name: "Cabin")])
        #expect(store.load().map(\.id) == ["site-2"])
        store.clear()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(store.load().isEmpty)
    }
}
