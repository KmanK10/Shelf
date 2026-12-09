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
    var accountLabel: String
    var kind: Kind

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

    /// Short chips: grouping (Series/Work) + media type (Comic/Book/Audiobook).
    var badges: [String] {
        switch kind {
        case .kavitaSeries(let hit):
            let grouping = hit.looksLikeSeries ? "Series" : "Work"
            return [grouping, hit.format?.mediaLabel ?? "Reading"]
        case .kavitaChapter(let chapter):
            return ["Work", chapter.resolvedFormat.mediaLabel]
        case .abs:
            return ["Work", "Audiobook"]
        }
    }

    var subtitle: String {
        switch kind {
        case .kavitaSeries(let hit):
            let library = hit.libraryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !library.isEmpty {
                return "\(accountLabel) · \(library)"
            }
            return accountLabel
        case .kavitaChapter(let chapter):
            let volume = chapter.volumeTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !volume.isEmpty {
                return "\(accountLabel) · \(volume)"
            }
            return accountLabel
        case .abs(let item):
            let author = item.author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !author.isEmpty {
                return "\(accountLabel) · \(author)"
            }
            return accountLabel
        }
    }

    var recentEntry: RecentSearchEntry {
        switch kind {
        case .kavitaSeries(let hit):
            return .kavita(accountId: accountId, accountLabel: accountLabel, hit: hit)
        case .kavitaChapter(let chapter):
            return .kavitaChapter(
                accountId: accountId,
                accountLabel: accountLabel,
                chapter: chapter
            )
        case .abs(let item):
            return .abs(accountId: accountId, accountLabel: accountLabel, item: item)
        }
    }
}
