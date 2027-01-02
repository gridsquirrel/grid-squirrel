import Foundation

/// Noncredential Control Center metadata. The app checks access separately on every read.
public struct BatterySaverSiteFile: Sendable {
    public struct Site: Codable, Equatable, Sendable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    private var writeOptions: Data.WritingOptions {
        #if os(iOS)
            [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
            .atomic
        #endif
    }

    public func load() -> [Site] {
        guard let data = try? Data(contentsOf: fileURL),
              let sites = try? JSONDecoder().decode([Site].self, from: data) else { return [] }
        return sites
    }
    public func save(_ sites: [Site]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(sites).write(
                to: fileURL, options: writeOptions)
        } catch { clear() }
    }
    public func clear() {
        try? Data("[]".utf8).write(to: fileURL, options: writeOptions)
        try? FileManager.default.removeItem(at: fileURL)
    }
}
