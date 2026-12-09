import Foundation
import ShelfCore

struct AbsStoredChapter: Codable, Equatable, Hashable {
    var title: String
    var start: Double
}

/// One audiobook saved under Application Support for offline listening.
struct AbsDownloadItem: Codable, Identifiable, Equatable, Hashable {
    var id: String { itemId }
    var itemId: String
    var accountId: String
    var accountLabel: String
    var libraryId: String?
    var title: String
    var author: String
    var durationSeconds: Double
    var currentTimeSeconds: Double
    var filenames: [String]
    /// Absolute start times for each downloaded track file (book timeline).
    var trackStarts: [Double]
    var chapters: [AbsStoredChapter]
    var downloadedAt: Date
    var fileSize: Int
    var needsSync: Bool

    enum CodingKeys: String, CodingKey {
        case itemId, accountId, accountLabel, libraryId, title, author
        case durationSeconds, currentTimeSeconds, filenames, trackStarts, chapters
        case downloadedAt, fileSize, needsSync
    }

    init(
        itemId: String,
        accountId: String,
        accountLabel: String,
        libraryId: String?,
        title: String,
        author: String,
        durationSeconds: Double,
        currentTimeSeconds: Double,
        filenames: [String],
        trackStarts: [Double] = [],
        chapters: [AbsStoredChapter] = [],
        downloadedAt: Date,
        fileSize: Int,
        needsSync: Bool
    ) {
        self.itemId = itemId
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.libraryId = libraryId
        self.title = title
        self.author = author
        self.durationSeconds = durationSeconds
        self.currentTimeSeconds = currentTimeSeconds
        self.filenames = filenames
        self.trackStarts = trackStarts
        self.chapters = chapters
        self.downloadedAt = downloadedAt
        self.fileSize = fileSize
        self.needsSync = needsSync
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try container.decode(String.self, forKey: .itemId)
        accountId = try container.decode(String.self, forKey: .accountId)
        accountLabel = try container.decode(String.self, forKey: .accountLabel)
        libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decode(String.self, forKey: .author)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        currentTimeSeconds = try container.decode(Double.self, forKey: .currentTimeSeconds)
        filenames = try container.decode([String].self, forKey: .filenames)
        trackStarts = try container.decodeIfPresent([Double].self, forKey: .trackStarts) ?? []
        chapters = try container.decodeIfPresent([AbsStoredChapter].self, forKey: .chapters) ?? []
        downloadedAt = try container.decode(Date.self, forKey: .downloadedAt)
        fileSize = try container.decode(Int.self, forKey: .fileSize)
        needsSync = try container.decodeIfPresent(Bool.self, forKey: .needsSync) ?? false
    }
}

enum AbsDownloadStore {
    private static let manifestName = "manifest.json"

    private static var rootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("ShelfAbsDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static var manifestURL: URL {
        rootURL.appendingPathComponent(manifestName)
    }

    static func loadAll() -> [AbsDownloadItem] {
        guard let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([AbsDownloadItem].self, from: data)
        else {
            return []
        }
        return items
            .filter { item in
                localTrackURLs(for: item).count == item.filenames.count && !item.filenames.isEmpty
            }
            .sorted { $0.downloadedAt > $1.downloadedAt }
    }

    static func item(itemId: String) -> AbsDownloadItem? {
        loadAll().first { $0.itemId == itemId }
    }

    static func directory(for itemId: String) -> URL {
        let url = rootURL.appendingPathComponent(itemId, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func localTrackURLs(for item: AbsDownloadItem) -> [URL] {
        let dir = directory(for: item.itemId)
        return item.filenames.map { dir.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func save(
        item: AbsLibraryItem,
        accountId: String,
        accountLabel: String,
        trackData: [(filename: String, data: Data)],
        trackStarts: [Double],
        chapters: [AbsStoredChapter],
        currentTimeSeconds: Double
    ) throws -> AbsDownloadItem {
        let dir = directory(for: item.id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var filenames: [String] = []
        var totalSize = 0
        for track in trackData {
            let cleaned = track.filename
                .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
                .joined()
            let name = cleaned.isEmpty ? "track-\(filenames.count + 1).m4b" : cleaned
            let destination = dir.appendingPathComponent(name)
            try track.data.write(to: destination, options: .atomic)
            filenames.append(name)
            totalSize += track.data.count
        }

        let saved = AbsDownloadItem(
            itemId: item.id,
            accountId: accountId,
            accountLabel: accountLabel,
            libraryId: item.libraryId,
            title: item.title,
            author: item.author,
            durationSeconds: item.durationSeconds,
            currentTimeSeconds: currentTimeSeconds,
            filenames: filenames,
            trackStarts: trackStarts,
            chapters: chapters,
            downloadedAt: Date(),
            fileSize: totalSize,
            needsSync: false
        )
        var items = loadAll().filter { $0.itemId != item.id }
        items.insert(saved, at: 0)
        try writeManifest(items)
        return saved
    }

    static func updateProgress(itemId: String, currentTimeSeconds: Double, needsSync: Bool) throws {
        var items = loadAll()
        guard let index = items.firstIndex(where: { $0.itemId == itemId }) else { return }
        items[index].currentTimeSeconds = max(0, currentTimeSeconds)
        items[index].needsSync = needsSync
        try writeManifest(items)
    }

    static func markSynced(itemId: String) throws {
        var items = loadAll()
        guard let index = items.firstIndex(where: { $0.itemId == itemId }) else { return }
        items[index].needsSync = false
        try writeManifest(items)
    }

    static func remove(_ item: AbsDownloadItem) throws {
        let dir = directory(for: item.itemId)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        try writeManifest(loadAll().filter { $0.itemId != item.itemId })
    }

    private static func writeManifest(_ items: [AbsDownloadItem]) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifestURL, options: .atomic)
    }
}
