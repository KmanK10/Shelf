import Foundation
import ShelfCore
import UIKit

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

    var format: MangaFormat {
        MangaFormat(apiValue: formatRaw)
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
        file: DownloadedFile
    ) throws -> DownloadItem {
        let cleaned = file.filename
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined()
        let filename = cleaned.isEmpty ? "chapter-\(chapter.id)" : cleaned
        let format = chapter.resolvedFormat == .unknown ? series.resolvedFormat : chapter.resolvedFormat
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
            fileSize: file.data.count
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

    static func remove(_ item: DownloadItem) throws {
        let url = fileURL(for: item)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let pages = pagesDirectory(for: item.chapterId)
        if FileManager.default.fileExists(atPath: pages.path) {
            try FileManager.default.removeItem(at: pages)
        }
        try writeManifest(loadAll().filter { $0.chapterId != item.chapterId })
    }

    static func pagesDirectory(for chapterId: Int) -> URL {
        rootURL.appendingPathComponent("pages-\(chapterId)", isDirectory: true)
    }

    private static func writeManifest(_ items: [DownloadItem]) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifestURL, options: .atomic)
    }
}
