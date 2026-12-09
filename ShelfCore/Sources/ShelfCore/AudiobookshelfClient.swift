import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Audiobookshelf REST client (login at `/login`, API under `/api`).
public actor AudiobookshelfClient {
    public nonisolated let address: ServerAddress
    private let session: URLSession
    private var token: String

    public init(address: ServerAddress, token: String = "", session: URLSession = .shared) {
        self.address = address
        self.token = token
        self.session = session
    }

    public func setToken(_ token: String) {
        self.token = token
    }

    public static func login(
        address: ServerAddress,
        username: String,
        password: String,
        session: URLSession = .shared
    ) async throws -> AbsLoginResponse {
        let body = try JSONEncoder().encode(AbsLoginBody(username: username, password: password))
        guard let loginURL = URL(string: address.display + "/login") else {
            throw KavitaError.invalidServerURL
        }
        var request = URLRequest(url: loginURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, _) = try await AbsHTTP.send(request, session: session)
        return try AbsHTTP.decode(AbsLoginResponse.self, from: data)
    }

    public func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, _) = try await AbsHTTP.send(request, session: session)
        return data
    }

    public func authorize() async throws -> AbsLoginResponse {
        let request = try apiRequest(path: "authorize")
        let (data, _) = try await perform(request)
        return try AbsHTTP.decode(AbsLoginResponse.self, from: data)
    }

    public func libraries() async throws -> [AbsLibrary] {
        let request = try apiRequest(path: "libraries")
        let (data, _) = try await perform(request)
        if let wrapped = try? AbsHTTP.decode(AbsLibrariesResponse.self, from: data) {
            return wrapped.libraries
        }
        return try AbsHTTP.decode([AbsLibrary].self, from: data)
    }

    public func items(in libraryId: String, page: Int = 0, limit: Int = 50) async throws -> AbsLibraryItemsPage {
        let request = try apiRequest(
            path: "libraries/\(libraryId)/items",
            query: [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "sort", value: "media.metadata.title"),
                URLQueryItem(name: "minified", value: "0"),
                URLQueryItem(name: "include", value: "progress")
            ]
        )
        let (data, _) = try await perform(request)
        return try AbsHTTP.decode(AbsLibraryItemsPage.self, from: data)
    }

    public func item(id: String) async throws -> AbsLibraryItem {
        let request = try apiRequest(
            path: "items/\(id)",
            query: [
                URLQueryItem(name: "expanded", value: "1"),
                URLQueryItem(name: "include", value: "progress")
            ]
        )
        let (data, _) = try await perform(request)
        return try AbsHTTP.decode(AbsLibraryItem.self, from: data)
    }

    /// Search one library (`GET /api/libraries/:id/search?q=`).
    public func search(libraryId: String, query: String, limit: Int = 24) async throws -> [AbsLibraryItem] {
        let request = try apiRequest(
            path: "libraries/\(libraryId)/search",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(limit))
            ]
        )
        let (data, _) = try await perform(request)
        let response = try AbsHTTP.decode(AbsLibrarySearchResponse.self, from: data)
        let rows = (response.book ?? []) + (response.podcast ?? [])
        return rows.compactMap(\.libraryItem)
    }

    public func progress(itemId: String) async throws -> AbsMediaProgress? {
        let request = try apiRequest(path: "me/progress/\(itemId)")
        do {
            let (data, response) = try await perform(request)
            if response.statusCode == 204 || data.isEmpty {
                return nil
            }
            return try AbsHTTP.decode(AbsMediaProgress.self, from: data)
        } catch KavitaError.http(404, _) {
            return nil
        }
    }

    public func itemsInProgress(limit: Int = 25) async throws -> [AbsLibraryItem] {
        let request = try apiRequest(
            path: "me/items-in-progress",
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
        let (data, response) = try await perform(request)
        if let page = try? AbsHTTP.decode(AbsLibraryItemsPage.self, from: data) {
            return page.results
        }
        if let items = try? AbsHTTP.decode([AbsLibraryItem].self, from: data) {
            return items
        }
        // Some ABS versions wrap under `libraryItems`.
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["libraryItems"],
           let wrapped = try? JSONSerialization.data(withJSONObject: raw) {
            return try AbsHTTP.decode([AbsLibraryItem].self, from: wrapped)
        }
        throw KavitaError.decoding("Unexpected items-in-progress payload (\(response.statusCode)).")
    }

    public func startPlayback(itemId: String, deviceId: String) async throws -> AbsPlaybackSession {
        let body = try JSONEncoder().encode(
            AbsPlayBody(
                deviceInfo: AbsDeviceInfo(
                    deviceId: deviceId,
                    clientName: "Shelf",
                    clientVersion: "1.0",
                    manufacturer: "Apple",
                    model: "iPhone"
                ),
                forceDirectPlay: true,
                supportedMimeTypes: [
                    "audio/mpeg",
                    "audio/mp4",
                    "audio/aac",
                    "audio/flac",
                    "audio/x-m4a",
                    "audio/m4b"
                ],
                mediaPlayer: "AVPlayer"
            )
        )
        let request = try apiRequest(path: "items/\(itemId)/play", method: "POST", body: body)
        let (data, _) = try await perform(request)
        return try AbsHTTP.decode(AbsPlaybackSession.self, from: data)
    }

    public func syncProgress(itemId: String, currentTime: Double, duration: Double, isFinished: Bool) async throws {
        let progress = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
        let body = try JSONEncoder().encode(
            AbsProgressBody(
                duration: duration,
                progress: progress,
                currentTime: currentTime,
                isFinished: isFinished
            )
        )
        let request = try apiRequest(path: "me/progress/\(itemId)", method: "PATCH", body: body)
        _ = try await perform(request)
    }

    public func markFinished(itemId: String, finished: Bool) async throws {
        if finished {
            try await syncProgress(itemId: itemId, currentTime: 0, duration: 1, isFinished: true)
        } else {
            let body = try JSONEncoder().encode(
                AbsProgressBody(duration: 0, progress: 0, currentTime: 0, isFinished: false)
            )
            let request = try apiRequest(path: "me/progress/\(itemId)", method: "PATCH", body: body)
            _ = try await perform(request)
        }
    }

    /// Downloads one audio file for offline listening (`/api/items/:id/file/:ino/download`).
    public func downloadFile(
        itemId: String,
        fileId: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        let request = try apiRequest(path: "items/\(itemId)/file/\(fileId)/download")
        let (data, _) = try await AbsHTTP.send(request, session: session, onProgress: onProgress)
        guard !data.isEmpty else {
            throw KavitaError.transport("Audiobookshelf returned an empty audio file.")
        }
        return data
    }

    public func syncSession(sessionId: String, currentTime: Double, timeListening: Double) async throws {
        let body = try JSONEncoder().encode(
            AbsSessionSyncBody(currentTime: currentTime, timeListening: timeListening)
        )
        let request = try apiRequest(path: "session/\(sessionId)/sync", method: "POST", body: body)
        _ = try await perform(request)
    }

    public func closeSession(sessionId: String) async throws {
        let request = try apiRequest(path: "session/\(sessionId)/close", method: "POST", body: Data("{}".utf8))
        _ = try await perform(request)
    }

    public nonisolated func coverURL(itemId: String, token: String) -> URL? {
        address.endpoint(
            "items/\(itemId)/cover",
            query: [URLQueryItem(name: "token", value: token)]
        )
    }

    public nonisolated func absoluteMediaURL(_ contentUrl: String, token: String) -> URL? {
        let trimmed = contentUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            return appendToken(absolute, token: token)
        }
        let path = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        guard var components = URLComponents(url: address.origin, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = path
        guard let url = components.url else { return nil }
        return appendToken(url, token: token)
    }

    private nonisolated func appendToken(_ url: URL, token: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items = components.queryItems ?? []
        if !items.contains(where: { $0.name == "token" }) {
            items.append(URLQueryItem(name: "token", value: token))
        }
        components.queryItems = items
        return components.url ?? url
    }

    private func apiRequest(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        guard let url = address.endpoint(path, query: query) else {
            throw KavitaError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await AbsHTTP.send(request, session: session)
    }
}

/// Free of actor instance/static lookup issues Xcode flags on `AudiobookshelfClient.send`.
private enum AbsHTTP {
    static func send(
        _ request: URLRequest,
        session: URLSession,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await HTTPDownload.data(
                for: request,
                session: session,
                onProgress: onProgress
            )
        } catch {
            throw KavitaError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw KavitaError.transport("Audiobookshelf returned a non-HTTP response.")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw KavitaError.unauthorized(message.isEmpty ? "Audiobookshelf rejected this session." : message)
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw KavitaError.http(http.statusCode, message)
        }
        return (data, http)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw KavitaError.decoding(error.localizedDescription)
        }
    }
}

private struct AbsLoginBody: Encodable {
    var username: String
    var password: String
}

private struct AbsDeviceInfo: Encodable {
    var deviceId: String
    var clientName: String
    var clientVersion: String
    var manufacturer: String
    var model: String
}

private struct AbsPlayBody: Encodable {
    var deviceInfo: AbsDeviceInfo
    var forceDirectPlay: Bool
    var supportedMimeTypes: [String]
    var mediaPlayer: String
}

private struct AbsProgressBody: Encodable {
    var duration: Double
    var progress: Double
    var currentTime: Double
    var isFinished: Bool
}

private struct AbsSessionSyncBody: Encodable {
    var currentTime: Double
    var timeListening: Double
}
