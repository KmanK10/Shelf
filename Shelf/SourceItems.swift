import Foundation
import ShelfCore

/// A Kavita or Audiobookshelf library row tagged with which saved account it came from.
struct SourcedLibrary: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var kind: SourceKind
    var kavita: Library?
    var abs: AbsLibrary?

    var id: String {
        switch kind {
        case .kavita:
            return "\(accountId):k:\(kavita?.id ?? 0)"
        case .audiobookshelf:
            return "\(accountId):a:\(abs?.id ?? "")"
        }
    }

    var name: String {
        kavita?.displayName ?? abs?.name ?? "Library"
    }
}

struct SourcedSeries: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var series: Series

    var id: String { "\(accountId):s:\(series.id)" }
}

struct SourcedListeningItem: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var item: AbsLibraryItem

    var id: String { "\(accountId):i:\(item.id)" }
}

struct SourcedSearchHit: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var hit: SearchHit

    var id: String { "\(accountId):q:\(hit.seriesId)" }
}
