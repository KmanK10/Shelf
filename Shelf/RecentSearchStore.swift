import Foundation
import ShelfCore

/// A title the user opened from Search (not the typed query string).
struct RecentSearchEntry: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, Hashable {
        case kavitaSeries
        case kavitaChapter
        case absItem
    }

    var id: String
    var accountId: String
    var accountLabel: String
    var kind: Kind
    var entityId: String
    var title: String
    var subtitle: String
    var badges: [String]
    var openedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, accountId, accountLabel, kind, entityId, title, subtitle, badges, openedAt
    }

    init(
        id: String,
        accountId: String,
        accountLabel: String,
        kind: Kind,
        entityId: String,
        title: String,
        subtitle: String,
        badges: [String],
        openedAt: Date
    ) {
        self.id = id
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.kind = kind
        self.entityId = entityId
        self.title = title
        self.subtitle = subtitle
        self.badges = badges
        self.openedAt = openedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        accountId = try container.decode(String.self, forKey: .accountId)
        accountLabel = try container.decode(String.self, forKey: .accountLabel)
        kind = try container.decode(Kind.self, forKey: .kind)
        entityId = try container.decode(String.self, forKey: .entityId)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decode(String.self, forKey: .subtitle)
        badges = try container.decodeIfPresent([String].self, forKey: .badges) ?? []
        openedAt = try container.decode(Date.self, forKey: .openedAt)
    }

    private static func accountLabel(username: String, sourceKind: SourceKind) -> String {
        "\(username) · \(sourceKind.title)"
    }

    private static func recentSubtitle(libraryName: String?, media: String, username: String) -> String {
        let context = libraryName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? media
        return "\(context) · \(username)"
    }

    static func kavita(
        accountId: String,
        username: String,
        sourceKind: SourceKind,
        hit: SearchHit,
        libraryName: String?
    ) -> RecentSearchEntry {
        let media = hit.format?.mediaLabel ?? "Reading"
        let library = libraryName ?? hit.libraryName
        return RecentSearchEntry(
            id: "\(accountId):k:\(hit.seriesId)",
            accountId: accountId,
            accountLabel: accountLabel(username: username, sourceKind: sourceKind),
            kind: .kavitaSeries,
            entityId: String(hit.seriesId),
            title: hit.displayName,
            subtitle: recentSubtitle(libraryName: library, media: media, username: username),
            badges: ["Series", media],
            openedAt: Date()
        )
    }

    static func kavitaChapter(
        accountId: String,
        username: String,
        sourceKind: SourceKind,
        chapter: Chapter,
        libraryName: String?
    ) -> RecentSearchEntry {
        let media = chapter.resolvedFormat.mediaLabel
        return RecentSearchEntry(
            id: "\(accountId):c:\(chapter.id)",
            accountId: accountId,
            accountLabel: accountLabel(username: username, sourceKind: sourceKind),
            kind: .kavitaChapter,
            entityId: String(chapter.id),
            title: chapter.displayTitle,
            subtitle: recentSubtitle(libraryName: libraryName, media: media, username: username),
            badges: [media],
            openedAt: Date()
        )
    }

    static func abs(
        accountId: String,
        username: String,
        sourceKind: SourceKind,
        item: AbsLibraryItem,
        libraryName: String?
    ) -> RecentSearchEntry {
        RecentSearchEntry(
            id: "\(accountId):a:\(item.id)",
            accountId: accountId,
            accountLabel: accountLabel(username: username, sourceKind: sourceKind),
            kind: .absItem,
            entityId: item.id,
            title: item.title,
            subtitle: recentSubtitle(libraryName: libraryName, media: "Audiobook", username: username),
            badges: ["Audiobook"],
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
