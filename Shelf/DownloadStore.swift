import Foundation
import ShelfCore

/// One chapter saved under Application Support for offline reading.
struct DownloadItem: Codable, Identifiable, Equatable {
    var id: Int { chapterId }
    var chapterId: Int
    var seriesId: Int
    var volumeId: Int
    var libraryId: Int
    var title: String
    var seriesTitle: String
    var formatRaw: Int
    var pageCount: Int
    var koreaderHash: String?
    var filename: String
    var downloadedAt: Date
    var fileSize: Int
    /// Last page index read offline or captured when the file was downloaded.
    var pageIndex: Int
    var bookScrollId: String?
    /// True when local progress should be pushed to Kavita once online.
    var needsSync: Bool
    /// Source account that produced this download (nil for older manifests).
    var accountId: String? = nil
    var accountLabel: String? = nil

    var format: MangaFormat {
        MangaFormat(apiValue: formatRaw)
    }

    func asChapter() -> Chapter {
        Chapter(
            id: chapterId,
            title: title,
            titleName: title,
            pages: pageCount,
            pagesRead: pageIndex,
            volumeId: volumeId,
            files: [MangaFile(id: chapterId, pages: pageCount, format: format, koreaderHash: koreaderHash)]
        )
    }

    func asSeries() -> Series {
        Series(
            id: seriesId,
            name: seriesTitle,
            format: format,
            libraryId: libraryId
        )
    }

    enum CodingKeys: String, CodingKey {
        case chapterId, seriesId, volumeId, libraryId, title, seriesTitle
        case formatRaw, pageCount, koreaderHash, filename, downloadedAt, fileSize
        case pageIndex, bookScrollId, needsSync, accountId, accountLabel
    }

    init(
        chapterId: Int,
        seriesId: Int,
        volumeId: Int,
        libraryId: Int,
        title: String,
        seriesTitle: String,
        formatRaw: Int,
        pageCount: Int,
        koreaderHash: String?,
        filename: String,
        downloadedAt: Date,
        fileSize: Int,
        pageIndex: Int = 0,
        bookScrollId: String? = nil,
        needsSync: Bool = false,
        accountId: String? = nil,
        accountLabel: String? = nil
    ) {
        self.chapterId = chapterId
        self.seriesId = seriesId
        self.volumeId = volumeId
        self.libraryId = libraryId
        self.title = title
        self.seriesTitle = seriesTitle
        self.formatRaw = formatRaw
        self.pageCount = pageCount
        self.koreaderHash = koreaderHash
        self.filename = filename
        self.downloadedAt = downloadedAt
        self.fileSize = fileSize
        self.pageIndex = pageIndex
        self.bookScrollId = bookScrollId
        self.needsSync = needsSync
        self.accountId = accountId
        self.accountLabel = accountLabel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapterId = try container.decode(Int.self, forKey: .chapterId)
        seriesId = try container.decode(Int.self, forKey: .seriesId)
        volumeId = try container.decode(Int.self, forKey: .volumeId)
        libraryId = try container.decode(Int.self, forKey: .libraryId)
        title = try container.decode(String.self, forKey: .title)
        seriesTitle = try container.decode(String.self, forKey: .seriesTitle)
        formatRaw = try container.decode(Int.self, forKey: .formatRaw)
        pageCount = try container.decode(Int.self, forKey: .pageCount)
        koreaderHash = try container.decodeIfPresent(String.self, forKey: .koreaderHash)
        filename = try container.decode(String.self, forKey: .filename)
        downloadedAt = try container.decode(Date.self, forKey: .downloadedAt)
        fileSize = try container.decode(Int.self, forKey: .fileSize)
        pageIndex = try container.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        bookScrollId = try container.decodeIfPresent(String.self, forKey: .bookScrollId)
        needsSync = try container.decodeIfPresent(Bool.self, forKey: .needsSync) ?? false
        accountId = try container.decodeIfPresent(String.self, forKey: .accountId)
        accountLabel = try container.decodeIfPresent(String.self, forKey: .accountLabel)
    }
}

enum DownloadStore {
    private static let manifestName = "manifest.json"

    private static var rootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("ShelfDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static var manifestURL: URL {
        rootURL.appendingPathComponent(manifestName)
    }

    static func loadAll() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([DownloadItem].self, from: data)
        else {
            return []
        }
        return items
            .filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
            .sorted { $0.downloadedAt > $1.downloadedAt }
    }

    static func item(chapterId: Int) -> DownloadItem? {
        loadAll().first { $0.chapterId == chapterId }
    }

    static func fileURL(for item: DownloadItem) -> URL {
        rootURL.appendingPathComponent("\(item.chapterId)-\(item.filename)")
    }

    static func save(
        chapter: Chapter,
        series: Series,
        file: DownloadedFile,
        pageIndex: Int,
        bookScrollId: String?,
        accountId: String? = nil,
        accountLabel: String? = nil
    ) throws -> DownloadItem {
        let cleaned = file.filename
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined()
        let filename = cleaned.isEmpty ? "chapter-\(chapter.id)" : cleaned
        let format = chapter.resolvedFormat == .unknown ? series.resolvedFormat : chapter.resolvedFormat
        let count = max(chapter.pageCount, 1)
        let clampedPage = min(max(0, pageIndex), count - 1)
        let item = DownloadItem(
            chapterId: chapter.id,
            seriesId: series.id,
            volumeId: chapter.volumeId ?? 0,
            libraryId: series.resolvedLibraryId,
            title: chapter.displayTitle,
            seriesTitle: series.displayName,
            formatRaw: format.rawValue,
            pageCount: chapter.pageCount,
            koreaderHash: chapter.koreaderHash,
            filename: filename,
            downloadedAt: Date(),
            fileSize: file.data.count,
            pageIndex: clampedPage,
            bookScrollId: bookScrollId,
            needsSync: false,
            accountId: accountId,
            accountLabel: accountLabel
        )
        let destination = fileURL(for: item)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try file.data.write(to: destination, options: .atomic)
        var items = loadAll().filter { $0.chapterId != chapter.id }
        items.insert(item, at: 0)
        try writeManifest(items)
        return item
    }

    static func updateProgress(chapterId: Int, pageIndex: Int, pageCount: Int, bookScrollId: String?, needsSync: Bool) throws {
        var items = loadAll()
        guard let index = items.firstIndex(where: { $0.chapterId == chapterId }) else { return }
        let count = max(pageCount, items[index].pageCount, 1)
        items[index].pageIndex = min(max(0, pageIndex), count - 1)
        items[index].pageCount = max(items[index].pageCount, pageCount)
        items[index].bookScrollId = bookScrollId
        items[index].needsSync = needsSync
        try writeManifest(items)
    }

    static func markSynced(chapterId: Int) throws {
        var items = loadAll()
        guard let index = items.firstIndex(where: { $0.chapterId == chapterId }) else { return }
        items[index].needsSync = false
        try writeManifest(items)
    }

    static func remove(_ item: DownloadItem) throws {
        let url = fileURL(for: item)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let pages = pagesDirectory(for: item.chapterId)
        if FileManager.default.fileExists(atPath: pages.path) {
            try FileManager.default.removeItem(at: pages)
        }
        let epub = epubDirectory(for: item.chapterId)
        if FileManager.default.fileExists(atPath: epub.path) {
            try FileManager.default.removeItem(at: epub)
        }
        try writeManifest(loadAll().filter { $0.chapterId != item.chapterId })
    }

    static func pagesDirectory(for chapterId: Int) -> URL {
        rootURL.appendingPathComponent("pages-\(chapterId)", isDirectory: true)
    }

    static func epubDirectory(for chapterId: Int) -> URL {
        rootURL.appendingPathComponent("epub-\(chapterId)", isDirectory: true)
    }

    private static func writeManifest(_ items: [DownloadItem]) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifestURL, options: .atomic)
    }
}
