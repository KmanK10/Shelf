import Foundation
import ShelfCore

/// Unified search row for Kavita series/chapters and Audiobookshelf titles.
struct LibrarySearchResult: Identifiable, Hashable {
    enum Kind: Hashable {
        case kavitaSeries(SearchHit)
        case kavitaChapter(Chapter)
        case abs(AbsLibraryItem)
    }

    var accountId: String
    var username: String
    var sourceKind: SourceKind
    var libraryName: String?
    var kind: Kind

    /// Legacy combined label (`username · Kavita`) kept for older call sites.
    var accountLabel: String { "\(username) · \(sourceKind.title)" }

    var id: String {
        switch kind {
        case .kavitaSeries(let hit):
            return "\(accountId):k:\(hit.seriesId)"
        case .kavitaChapter(let chapter):
            return "\(accountId):c:\(chapter.id)"
        case .abs(let item):
            return "\(accountId):a:\(item.id)"
        }
    }

    var title: String {
        switch kind {
        case .kavitaSeries(let hit):
            return hit.displayName
        case .kavitaChapter(let chapter):
            return chapter.displayTitle
        case .abs(let item):
            return item.title
        }
    }

    /// Chips: "Series" for multi-item Kavita series; otherwise just the media type.
    var badges: [String] {
        switch kind {
        case .kavitaSeries(let hit):
            return ["Series", hit.format?.mediaLabel ?? "Reading"]
        case .kavitaChapter(let chapter):
            return [chapter.resolvedFormat.mediaLabel]
        case .abs:
            return ["Audiobook"]
        }
    }

    private var mediaLabel: String {
        switch kind {
        case .kavitaSeries(let hit):
            return hit.format?.mediaLabel ?? "Reading"
        case .kavitaChapter(let chapter):
            return chapter.resolvedFormat.mediaLabel
        case .abs:
            return "Audiobook"
        }
    }

    /// Live search footer: source server, then username.
    var subtitle: String {
        "\(sourceKind.title) · \(username)"
    }

    /// Recents footer: library (or content type), then username.
    var recentSubtitle: String {
        let context = libraryName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? mediaLabel
        return "\(context) · \(username)"
    }

    var recentEntry: RecentSearchEntry {
        switch kind {
        case .kavitaSeries(let hit):
            return .kavita(
                accountId: accountId,
                username: username,
                sourceKind: sourceKind,
                hit: hit,
                libraryName: libraryName
            )
        case .kavitaChapter(let chapter):
            return .kavitaChapter(
                accountId: accountId,
                username: username,
                sourceKind: sourceKind,
                chapter: chapter,
                libraryName: libraryName
            )
        case .abs(let item):
            return .abs(
                accountId: accountId,
                username: username,
                sourceKind: sourceKind,
                item: item,
                libraryName: libraryName
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
