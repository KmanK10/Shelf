import Foundation
import ShelfCore

/// A title the user opened from Search (not the typed query string).
struct RecentSearchEntry: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, Hashable {
        case kavitaSeries
        case absItem
    }

    var id: String
    var accountId: String
    var accountLabel: String
    var kind: Kind
    var entityId: String
    var title: String
    var subtitle: String
    var openedAt: Date

    static func kavita(accountId: String, accountLabel: String, hit: SearchHit) -> RecentSearchEntry {
        RecentSearchEntry(
            id: "\(accountId):k:\(hit.seriesId)",
            accountId: accountId,
            accountLabel: accountLabel,
            kind: .kavitaSeries,
            entityId: String(hit.seriesId),
            title: hit.displayName,
            subtitle: hit.libraryName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? accountLabel,
            openedAt: Date()
        )
    }

    static func abs(accountId: String, accountLabel: String, item: AbsLibraryItem) -> RecentSearchEntry {
        let author = item.author.trimmingCharacters(in: .whitespacesAndNewlines)
        return RecentSearchEntry(
            id: "\(accountId):a:\(item.id)",
            accountId: accountId,
            accountLabel: accountLabel,
            kind: .absItem,
            entityId: item.id,
            title: item.title,
            subtitle: author.isEmpty ? accountLabel : author,
            openedAt: Date()
        )
    }
}

enum RecentSearchStore {
    private static let key = "recentSearchEntries"
    private static let limit = 24

    static func load() -> [RecentSearchEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RecentSearchEntry].self, from: data)
        else {
            return []
        }
        return decoded.sorted { $0.openedAt > $1.openedAt }
    }

    static func save(_ entries: [RecentSearchEntry]) {
        let trimmed = Array(entries.sorted { $0.openedAt > $1.openedAt }.prefix(limit))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func record(_ entry: RecentSearchEntry) -> [RecentSearchEntry] {
        var next = load().filter { $0.id != entry.id }
        next.insert(entry, at: 0)
        save(next)
        return load()
    }

    static func remove(id: String) -> [RecentSearchEntry] {
        let next = load().filter { $0.id != id }
        save(next)
        return next
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
