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
    var username: String
    var series: Series

    var id: String { "\(accountId):s:\(series.id)" }

    /// Continue card footer: library (or content type) · username.
    var cardCaption: String {
        let library = series.libraryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let context = library.isEmpty ? series.resolvedFormat.mediaLabel : library
        return "\(context) · \(username)"
    }
}

struct SourcedListeningItem: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var username: String
    var libraryName: String?
    var item: AbsLibraryItem

    var id: String { "\(accountId):i:\(item.id)" }

    /// Continue card footer: library (or Audiobook) · username.
    var cardCaption: String {
        let library = libraryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let context = library.isEmpty ? "Audiobook" : library
        return "\(context) · \(username)"
    }
}

struct SourcedSearchHit: Identifiable, Hashable {
    var accountId: String
    var accountLabel: String
    var hit: SearchHit

    var id: String { "\(accountId):q:\(hit.seriesId)" }
}
