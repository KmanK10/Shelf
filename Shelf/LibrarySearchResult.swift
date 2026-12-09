import Foundation
import ShelfCore

/// Unified search row for Kavita series and Audiobookshelf titles.
struct LibrarySearchResult: Identifiable, Hashable {
    enum Kind: Hashable {
        case kavita(SearchHit)
        case abs(AbsLibraryItem)
    }

    var accountId: String
    var accountLabel: String
    var kind: Kind

    var id: String {
        switch kind {
        case .kavita(let hit):
            return "\(accountId):k:\(hit.seriesId)"
        case .abs(let item):
            return "\(accountId):a:\(item.id)"
        }
    }

    var title: String {
        switch kind {
        case .kavita(let hit):
            return hit.displayName
        case .abs(let item):
            return item.title
        }
    }

    var subtitle: String {
        switch kind {
        case .kavita(let hit):
            let library = hit.libraryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !library.isEmpty {
                return "\(accountLabel) · \(library)"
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
        case .kavita(let hit):
            return .kavita(accountId: accountId, accountLabel: accountLabel, hit: hit)
        case .abs(let item):
            return .abs(accountId: accountId, accountLabel: accountLabel, item: item)
        }
    }
}
