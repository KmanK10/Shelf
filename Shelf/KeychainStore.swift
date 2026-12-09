import Foundation
import Security
import ShelfCore

struct StoredSession: Codable, Equatable, Identifiable {
    var id: String
    var kind: SourceKind
    var serverURL: String
    var username: String
    var password: String
    var token: String
    var refreshToken: String
    var apiKey: String
    var deviceId: String
    var kavitaVersion: String?

    var sourceTitle: String { kind.title }

    var accountLabel: String {
        "\(username) · \(kind.title)"
    }

    init(
        id: String = UUID().uuidString,
        kind: SourceKind = .kavita,
        serverURL: String,
        username: String,
        password: String,
        token: String,
        refreshToken: String = "",
        apiKey: String = "",
        deviceId: String,
        kavitaVersion: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.token = token
        self.refreshToken = refreshToken
        self.apiKey = apiKey
        self.deviceId = deviceId
        self.kavitaVersion = kavitaVersion
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, serverURL, username, password, token, refreshToken, apiKey, deviceId, kavitaVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try container.decodeIfPresent(SourceKind.self, forKey: .kind) ?? .kavita
        serverURL = try container.decode(String.self, forKey: .serverURL)
        username = try container.decode(String.self, forKey: .username)
        password = try container.decode(String.self, forKey: .password)
        token = try container.decode(String.self, forKey: .token)
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        deviceId = try container.decode(String.self, forKey: .deviceId)
        kavitaVersion = try container.decodeIfPresent(String.self, forKey: .kavitaVersion)
    }
}

struct KeychainAccounts: Codable, Equatable {
    var accounts: [StoredSession]
    var activeAccountId: String?

    var active: StoredSession? {
        if let activeAccountId,
           let match = accounts.first(where: { $0.id == activeAccountId }) {
            return match
        }
        return accounts.first
    }
}

enum KeychainStore {
    private static let service = "com.kiefermenard.shelf"
    private static let account = "kavita-session"

    static func loadAccounts() throws -> KeychainAccounts {
        guard let data = try loadData() else {
            return KeychainAccounts(accounts: [], activeAccountId: nil)
        }
        if let accounts = try? JSONDecoder().decode(KeychainAccounts.self, from: data),
           !accounts.accounts.isEmpty || dataContainsAccountsKey(data) {
            return accounts
        }
        // Legacy single-session blob from the Kavita-only Keychain format.
        let legacy = try JSONDecoder().decode(StoredSession.self, from: data)
        return KeychainAccounts(accounts: [legacy], activeAccountId: legacy.id)
    }

    static func saveAccounts(_ payload: KeychainAccounts) throws {
        let data = try JSONEncoder().encode(payload)
        try saveData(data)
    }

    static func load() throws -> StoredSession? {
        try loadAccounts().active
    }

    /// Upserts `session` and makes it the active account.
    static func save(_ session: StoredSession) throws {
        var payload = try loadAccounts()
        if let index = payload.accounts.firstIndex(where: { $0.id == session.id }) {
            payload.accounts[index] = session
        } else if let index = payload.accounts.firstIndex(where: {
            $0.kind == session.kind
                && $0.serverURL == session.serverURL
                && $0.username.caseInsensitiveCompare(session.username) == .orderedSame
        }) {
            var merged = session
            merged.id = payload.accounts[index].id
            payload.accounts[index] = merged
        } else {
            payload.accounts.append(session)
        }
        payload.activeAccountId = session.id
        try saveAccounts(payload)
    }

    static func setActiveAccountId(_ id: String) throws {
        var payload = try loadAccounts()
        guard payload.accounts.contains(where: { $0.id == id }) else { return }
        payload.activeAccountId = id
        try saveAccounts(payload)
    }

    static func deleteAccount(id: String) throws {
        var payload = try loadAccounts()
        payload.accounts.removeAll { $0.id == id }
        if payload.activeAccountId == id {
            payload.activeAccountId = payload.accounts.first?.id
        }
        if payload.accounts.isEmpty {
            delete()
        } else {
            try saveAccounts(payload)
        }
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static func dataContainsAccountsKey(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["accounts"] != nil
    }

    private static func loadData() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data else {
            throw KeychainError(status: status)
        }
        return data
    }

    private static func saveData(_ data: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let existing = SecItemCopyMatching(baseQuery as CFDictionary, nil)
        if existing == errSecSuccess {
            let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            guard status == errSecSuccess else { throw KeychainError(status: status) }
            return
        }
        if existing != errSecItemNotFound {
            throw KeychainError(status: existing)
        }
        var insert = baseQuery
        attributes.forEach { insert[$0.key] = $0.value }
        let status = SecItemAdd(insert as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

struct KeychainError: Error, LocalizedError {
    var status: OSStatus

    var errorDescription: String? {
        "The Keychain could not store this Shelf session (status \(status))."
    }
}
