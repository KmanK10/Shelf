import Foundation
import Network
import SwiftUI
import UIKit
import ShelfCore

enum ShelfDefaults {
    static let direction = "readingDirection"
    static let allowUntrusted = "allowUntrustedCertificates"
    static let appearance = "appAppearance"
    static let skipInterval = "audiobookSkipInterval"
}

enum SkipInterval: Int, CaseIterable, Identifiable {
    case ten = 10
    case fifteen = 15
    case thirty = 30
    case fortyFive = 45
    case sixty = 60

    var id: Int { rawValue }

    var title: String { "\(rawValue) seconds" }

    var seconds: Double { Double(rawValue) }

    /// SF Symbol suffix used by `gobackward.*` / `goforward.*`.
    var symbolName: String { "\(rawValue)" }
}

enum ReadingDirection: String, CaseIterable, Identifiable {
    case leftToRight
    case rightToLeft

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftToRight: return "Left to right"
        case .rightToLeft: return "Right to left"
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct ReaderLaunch: Identifiable, Equatable {
    var id = UUID()
    var accountId: String?
    var chapterId: Int
    var seriesId: Int
    var volumeId: Int
    var libraryId: Int
    var title: String
    var seriesTitle: String
    var format: MangaFormat
    var koreaderHash: String?
    var pageCount: Int
    var beginAtStart = false
    var forcedPage: Int?
    /// Local PDF, EPUB package, or archive file when reading a download.
    var localFileURL: URL? = nil
    /// Extracted comic page files for offline archive reading.
    var localPageURLs: [URL]? = nil
    /// Local EPUB spine XHTML files (DocFragment order) for offline/online download reading.
    var localEpubSpine: [URL]? = nil
    /// Extract root for local EPUB resource access (CSS/images).
    var localEpubRoot: URL? = nil

    var isLocal: Bool { localFileURL != nil || localPageURLs != nil || localEpubSpine != nil }

    func replacing(chapter: Chapter, seriesTitle: String) -> ReaderLaunch {
        let format = chapter.resolvedFormat == .unknown ? self.format : chapter.resolvedFormat
        return ReaderLaunch(
            accountId: accountId,
            chapterId: chapter.id,
            seriesId: seriesId,
            volumeId: chapter.volumeId ?? volumeId,
            libraryId: libraryId,
            title: chapter.displayTitle,
            seriesTitle: seriesTitle,
            format: format,
            koreaderHash: chapter.koreaderHash,
            pageCount: chapter.pageCount
        )
    }
}

struct AudiobookLaunch: Identifiable, Equatable {
    var id: String
    var accountId: String
    var title: String
    var author: String
    var beginAtStart = false
}

/// In-flight download shown on the Downloads tab before the file lands in the store.
struct ActiveDownload: Identifiable, Equatable, Hashable {
    enum Kind: Equatable, Hashable {
        case chapter(id: Int, seriesId: Int, volumeId: Int?)
        case abs(itemId: String)
    }

    var id: String
    var kind: Kind
    var accountId: String
    var title: String
    var subtitle: String
    var progress: Double
}

@MainActor
@Observable
final class ShelfModel {
    private(set) var accounts: [StoredSession] = []
    /// Fallback account used when a call omits accountId (e.g. older downloads).
    private(set) var session: StoredSession?
    var isRestoring = true
    var sourcedLibraries: [SourcedLibrary] = []
    var sourcedOnDeck: [SourcedSeries] = []
    var sourcedListening: [SourcedListeningItem] = []
    var homeError: String?
    var loginMessage: String?
    var isLoadingHome = false
    var activeReader: ReaderLaunch?
    var activeAudiobook: AudiobookLaunch?
    var readerSyncError: String?
    var prefilledServer = ""
    var prefilledUsername = ""
    var prefilledSource: SourceKind = .kavita
    private(set) var downloads: [DownloadItem] = []
    private(set) var downloadingChapterIds: Set<Int> = []
    private(set) var absDownloads: [AbsDownloadItem] = []
    private(set) var downloadingAbsItemIds: Set<String> = []
    private(set) var activeDownloads: [ActiveDownload] = []
    /// Live fractions keyed by active-download id (`abs:…` / `chapter:…`) for reliable UI updates.
    private(set) var downloadProgressById: [String: Double] = [:]
    private(set) var recentSearches: [RecentSearchEntry] = []
    /// Bumped when the Search tab is tapped again while already selected.
    private(set) var searchFocusNonce: Int = 0
    private(set) var isOnline = true

    var hasKavitaAccounts: Bool { accounts.contains { $0.kind == .kavita } }
    var hasAudiobookshelfAccounts: Bool { accounts.contains { $0.kind == .audiobookshelf } }

    /// Source kind title (Kavita / Audiobookshelf) and username for detail footers.
    func sourceAttribution(accountId: String) -> (server: String, username: String)? {
        guard let account = accounts.first(where: { $0.id == accountId }) ?? (session?.id == accountId ? session : nil) else {
            return nil
        }
        return (account.kind.title, account.username)
    }
    /// Kept for Settings reading-direction section.
    var isKavitaSession: Bool { hasKavitaAccounts }
    var isAudiobookshelfSession: Bool { hasAudiobookshelfAccounts && !hasKavitaAccounts }

    var readingDirection: ReadingDirection {
        didSet {
            UserDefaults.standard.set(readingDirection.rawValue, forKey: ShelfDefaults.direction)
        }
    }

    /// App + book appearance. System follows the phone; Light keeps white book pages.
    var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: ShelfDefaults.appearance)
        }
    }

    var allowUntrustedCertificates: Bool {
        didSet {
            UserDefaults.standard.set(allowUntrustedCertificates, forKey: ShelfDefaults.allowUntrusted)
            trustDelegate.allowUntrusted = allowUntrustedCertificates
        }
    }

    /// How far skip back/forward jumps in the audiobook player (and lock-screen skip).
    var skipInterval: SkipInterval {
        didSet {
            UserDefaults.standard.set(skipInterval.rawValue, forKey: ShelfDefaults.skipInterval)
        }
    }

    @ObservationIgnored private var kavitaClients: [String: KavitaClient] = [:]
    @ObservationIgnored private var absClients: [String: AudiobookshelfClient] = [:]
    @ObservationIgnored private var didRestore = false
    @ObservationIgnored private var authRefresh: Task<Void, Error>?
    @ObservationIgnored private let trustDelegate = TrustDelegate()
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private let images = NSCache<NSURL, UIImage>()
    @ObservationIgnored private let bookPages = NSCache<NSString, NSString>()
    @ObservationIgnored private let epubResources = NSCache<NSURL, EpubResourceSchemeHandler.CacheEntry>()
    @ObservationIgnored private var bookPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var imagePrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private let pathQueue = DispatchQueue(label: "com.kiefermenard.shelf.network")

    init() {
        let storedDirection = UserDefaults.standard.string(forKey: ShelfDefaults.direction) ?? ""
        let storedAppearance = UserDefaults.standard.string(forKey: ShelfDefaults.appearance) ?? ""
        let allowUntrusted = UserDefaults.standard.bool(forKey: ShelfDefaults.allowUntrusted)
        let storedSkip = UserDefaults.standard.object(forKey: ShelfDefaults.skipInterval) as? Int
        readingDirection = ReadingDirection(rawValue: storedDirection) ?? .leftToRight
        appearance = AppAppearance(rawValue: storedAppearance) ?? .system
        allowUntrustedCertificates = allowUntrusted
        skipInterval = storedSkip.flatMap(SkipInterval.init(rawValue:)) ?? .fifteen
        trustDelegate.allowUntrusted = allowUntrusted
        bookPages.countLimit = 48
        epubResources.countLimit = 256
        images.countLimit = 64

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        urlSession = URLSession(configuration: configuration, delegate: trustDelegate, delegateQueue: nil)
        downloads = DownloadStore.loadAll()
        absDownloads = AbsDownloadStore.loadAll()
        recentSearches = RecentSearchStore.load()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let online = path.status == .satisfied
                let wasOnline = self.isOnline
                self.isOnline = online
                if !online {
                    self.homeError = "You’re offline. Open Downloads to read saved chapters."
                } else if !wasOnline {
                    self.homeError = nil
                    await self.syncDownloadProgressToServer()
                    await self.refreshHome()
                }
            }
        }
        pathMonitor.start(queue: pathQueue)

        do {
            let payload = try KeychainStore.loadAccounts()
            accounts = payload.accounts
            session = payload.active
        } catch {
            KeychainStore.delete()
            accounts = []
            session = nil
        }
        if let session {
            prefilledServer = session.serverURL
            prefilledUsername = session.username
            prefilledSource = session.kind
        }
        rebuildClients()
    }

    func restoreIfNeeded() async {
        guard !didRestore else { return }
        didRestore = true
        defer { isRestoring = false }
        guard !accounts.isEmpty else { return }
        downloads = DownloadStore.loadAll()
        absDownloads = AbsDownloadStore.loadAll()
        guard isOnline else {
            homeError = "You’re offline. Open Downloads to read saved chapters."
            return
        }
        await syncDownloadProgressToServer()
        await refreshHome()
    }

    func signIn(server: String, username: String, password: String, kind: SourceKind = .kavita) async throws {
        let address = try ServerAddress(userInput: server)
        switch kind {
        case .kavita:
            let account = try await KavitaClient.login(
                address: address,
                username: username,
                password: password,
                session: urlSession
            )
            let deviceId = UUID().uuidString
            try await adoptKavita(
                account: account,
                address: address,
                username: username,
                password: password,
                deviceId: deviceId
            )
        case .audiobookshelf:
            let login = try await AudiobookshelfClient.login(
                address: address,
                username: username,
                password: password,
                session: urlSession
            )
            try adoptAudiobookshelf(
                login: login,
                address: address,
                username: username,
                password: password,
                deviceId: UUID().uuidString
            )
        }
        loginMessage = nil
        await refreshHome()
    }

    /// Removes only the active account. Other saved sources stay signed in.
    func signOut() {
        removeActiveAccountPreservingOthers()
    }

    func signOutAll() {
        KeychainStore.delete()
        clearSessionState()
        accounts = []
    }

    /// Removes any saved source by id (active or not).
    func removeAccount(id: String) {
        if session?.id == id {
            removeActiveAccountPreservingOthers()
            return
        }
        try? KeychainStore.deleteAccount(id: id)
        reloadAccountsFromKeychain()
    }

    /// Re-authenticate an existing source after the server URL or credentials change.
    func updateAccount(
        id: String,
        server: String,
        username: String,
        password: String
    ) async throws {
        guard let existing = accounts.first(where: { $0.id == id })
                ?? (session?.id == id ? session : nil) else {
            throw KavitaError.unauthorized("That source is no longer saved.")
        }
        let address = try ServerAddress(userInput: server)
        switch existing.kind {
        case .kavita:
            let account = try await KavitaClient.login(
                address: address,
                username: username,
                password: password,
                session: urlSession
            )
            try await adoptKavita(
                account: account,
                address: address,
                username: username,
                password: password,
                deviceId: existing.deviceId,
                existingId: existing.id
            )
        case .audiobookshelf:
            let login = try await AudiobookshelfClient.login(
                address: address,
                username: username,
                password: password,
                session: urlSession
            )
            try adoptAudiobookshelf(
                login: login,
                address: address,
                username: username,
                password: password,
                deviceId: existing.deviceId,
                existingId: existing.id
            )
        }
        await refreshHome()
    }

    func refreshHome() async {
        guard !accounts.isEmpty else { return }
        downloads = DownloadStore.loadAll()
        absDownloads = AbsDownloadStore.loadAll()
        guard isOnline else {
            homeError = "You’re offline. Open Downloads to read saved chapters."
            isLoadingHome = false
            return
        }
        isLoadingHome = true
        defer { isLoadingHome = false }

        var libraries: [SourcedLibrary] = []
        var onDeck: [SourcedSeries] = []
        var listening: [SourcedListeningItem] = []
        var errors: [String] = []

        for account in accounts {
            let slice = await fetchHomeSlice(for: account)
            libraries.append(contentsOf: slice.libraries)
            onDeck.append(contentsOf: slice.onDeck)
            listening.append(contentsOf: slice.listening)
            if let error = slice.error {
                errors.append("\(slice.accountLabel): \(error)")
            }
        }

        sourcedLibraries = libraries.sorted {
            $0.accountLabel.localizedCaseInsensitiveCompare($1.accountLabel) == .orderedAscending
                || ($0.accountLabel == $1.accountLabel && $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending)
        }
        sourcedOnDeck = onDeck
        sourcedListening = listening
        homeError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    func refreshTokensQuietly() async {
        for account in accounts where account.kind == .kavita {
            try? await refreshSession(accountId: account.id)
        }
    }

    func absItems(accountId: String, libraryId: String, page: Int = 0) async throws -> AbsLibraryItemsPage {
        try await withAbsClient(accountId: accountId) { try await $0.items(in: libraryId, page: page, limit: 50) }
    }

    func openAudiobook(_ item: AbsLibraryItem, accountId: String, fromStart: Bool = false) {
        activeAudiobook = AudiobookLaunch(
            id: item.id,
            accountId: accountId,
            title: item.title,
            author: item.author,
            beginAtStart: fromStart
        )
    }

    func absItem(accountId: String, itemId: String) async throws -> AbsLibraryItem {
        var item = try await withAbsClient(accountId: accountId) { try await $0.item(id: itemId) }
        if item.userMediaProgress == nil,
           let progress = try? await withAbsClient(accountId: accountId, { try await $0.progress(itemId: itemId) }) {
            item.userMediaProgress = progress
        }
        return item
    }

    func markAbsFinished(accountId: String, itemId: String, finished: Bool) async throws {
        try await withAbsClient(accountId: accountId) { try await $0.markFinished(itemId: itemId, finished: finished) }
        await refreshHome()
    }

    func isAbsDownloading(itemId: String) -> Bool {
        downloadingAbsItemIds.contains(itemId)
    }

    func isAbsDownloaded(itemId: String) -> Bool {
        absDownloads.contains { $0.itemId == itemId }
    }

    func downloadProgress(absItemId: String) -> Double? {
        downloadProgressById["abs:\(absItemId)"]
    }

    /// Starts an audiobook download, or cancels it if one is already running for this item.
    func toggleAbsDownload(_ item: AbsLibraryItem, accountId: String) {
        let activeId = "abs:\(item.id)"
        if downloadTasks[activeId] != nil || downloadingAbsItemIds.contains(item.id) {
            cancelAbsDownload(itemId: item.id)
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.performAbsDownload(item, accountId: accountId, activeId: activeId)
            } catch is CancellationError {
                // Cancelled by the user.
            } catch {
                // Surface via the call site if needed; Downloads tab just clears the row.
            }
        }
        downloadTasks[activeId] = task
    }

    func cancelAbsDownload(itemId: String) {
        let activeId = "abs:\(itemId)"
        downloadTasks[activeId]?.cancel()
        downloadTasks[activeId] = nil
        setAbsDownloading(itemId, false)
        endActiveDownload(id: activeId)
    }

    @discardableResult
    func downloadAbsItem(_ item: AbsLibraryItem, accountId: String) async throws -> AbsDownloadItem {
        let activeId = "abs:\(item.id)"
        if downloadTasks[activeId] != nil || downloadingAbsItemIds.contains(item.id) {
            cancelAbsDownload(itemId: item.id)
            throw CancellationError()
        }
        return try await performAbsDownload(item, accountId: accountId, activeId: activeId)
    }

    private func performAbsDownload(
        _ item: AbsLibraryItem,
        accountId: String,
        activeId: String
    ) async throws -> AbsDownloadItem {
        guard !downloadingAbsItemIds.contains(item.id) else {
            if let existing = AbsDownloadStore.item(itemId: item.id) { return existing }
            throw KavitaError.transport("That download is already in progress.")
        }
        setAbsDownloading(item.id, true)
        beginActiveDownload(
            ActiveDownload(
                id: activeId,
                kind: .abs(itemId: item.id),
                accountId: accountId,
                title: item.title,
                subtitle: item.author.isEmpty ? "Audiobook" : item.author,
                progress: 0
            )
        )
        defer {
            downloadTasks[activeId] = nil
            // Success path clears these before updating absDownloads; cancel/error still need cleanup.
            if downloadingAbsItemIds.contains(item.id) {
                setAbsDownloading(item.id, false)
            }
            if activeDownloads.contains(where: { $0.id == activeId }) {
                endActiveDownload(id: activeId)
            }
        }

        try Task.checkCancellation()
        let detailed = try await absItem(accountId: accountId, itemId: item.id)
        let files = detailed.media?.audioFiles ?? []
        guard !files.isEmpty else {
            throw KavitaError.transport("This audiobook has no downloadable audio files.")
        }

        let downloadable = files.compactMap { file -> AbsAudioFile? in
            guard let fileId = file.ino, !fileId.isEmpty else { return nil }
            return file
        }
        guard !downloadable.isEmpty else {
            throw KavitaError.transport("Audiobookshelf did not return downloadable tracks.")
        }

        var trackData: [(filename: String, data: Data)] = []
        var trackStarts: [Double] = []
        var cursor: Double = 0
        let total = Double(downloadable.count)
        for (offset, file) in downloadable.enumerated() {
            try Task.checkCancellation()
            let fileId = file.ino!
            let baseProgress = Double(offset) / total
            let data = try await withAbsClient(accountId: accountId) {
                try await $0.downloadFile(itemId: item.id, fileId: fileId) { [weak self] fileFraction in
                    Task { @MainActor in
                        self?.updateActiveDownload(id: activeId, progress: baseProgress + (fileFraction / total))
                    }
                }
            }
            try Task.checkCancellation()
            let ext = file.metadata?.ext?.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let base = file.metadata?.filename?.isEmpty == false
                ? file.metadata!.filename!
                : "track-\(offset + 1).\(ext?.isEmpty == false ? ext! : "m4b")"
            trackData.append((base, data))
            trackStarts.append(cursor)
            cursor += max(0, file.duration ?? 0)
            updateActiveDownload(id: activeId, progress: Double(offset + 1) / total)
        }

        let label = account(id: accountId)?.accountLabel ?? "Audiobookshelf"
        let saved = try AbsDownloadStore.save(
            item: detailed,
            accountId: accountId,
            accountLabel: label,
            trackData: trackData,
            trackStarts: trackStarts,
            chapters: Self.storedChapters(from: detailed),
            currentTimeSeconds: detailed.currentTimeSeconds
        )
        // Clear in-flight state before publishing the finished download so the
        // detail button can flip straight to Remove Download.
        setAbsDownloading(item.id, false)
        endActiveDownload(id: activeId)
        absDownloads = AbsDownloadStore.loadAll()
        return saved
    }

    func removeAbsDownload(itemId: String) throws {
        guard let item = AbsDownloadStore.item(itemId: itemId) else {
            absDownloads = AbsDownloadStore.loadAll()
            return
        }
        try AbsDownloadStore.remove(item)
        cancelAbsDownload(itemId: itemId)
        absDownloads = AbsDownloadStore.loadAll()
    }

    func removeAbsDownload(_ item: AbsDownloadItem) throws {
        try removeAbsDownload(itemId: item.itemId)
    }

    func openAbsDownload(_ item: AbsDownloadItem) {
        activeAudiobook = AudiobookLaunch(
            id: item.itemId,
            accountId: item.accountId,
            title: item.title,
            author: item.author,
            beginAtStart: false
        )
    }

    func absCoverURL(accountId: String, itemId: String) -> URL? {
        guard let account = account(id: accountId),
              let client = absClients[accountId] else { return nil }
        return client.coverURL(itemId: itemId, token: account.token)
    }

    func absCoverImage(accountId: String, itemId: String) async -> UIImage? {
        guard let url = absCoverURL(accountId: accountId, itemId: itemId),
              let client = absClients[accountId] else { return nil }
        if let cached = images.object(forKey: url as NSURL) {
            return cached
        }
        do {
            let data = try await client.data(from: url)
            guard let image = UIImage(data: data) else { return nil }
            images.setObject(image, forKey: url as NSURL)
            return image
        } catch {
            return nil
        }
    }

    func startAbsPlayback(
        accountId: String,
        itemId: String,
        fromStart: Bool = false
    ) async throws -> (
        session: AbsPlaybackSession?,
        urls: [URL],
        trackStarts: [Double],
        chapters: [AbsStoredChapter],
        startAt: Double,
        durationHint: Double
    ) {
        if let download = AbsDownloadStore.item(itemId: itemId) {
            let urls = AbsDownloadStore.localTrackURLs(for: download)
            guard !urls.isEmpty else {
                throw KavitaError.transport("This download is missing local audio files.")
            }
            let starts = normalizedTrackStarts(download.trackStarts, count: urls.count)
            let chapters = download.chapters.isEmpty
                ? chaptersFromTrackStarts(starts, duration: download.durationSeconds)
                : download.chapters
            let startAt = fromStart ? 0 : max(0, download.currentTimeSeconds)
            return (nil, urls, starts, chapters, startAt, download.durationSeconds)
        }

        let account = try requireAccount(id: accountId)
        let detailed = try? await absItem(accountId: accountId, itemId: itemId)
        let playback = try await withAbsClient(accountId: accountId) {
            try await $0.startPlayback(itemId: itemId, deviceId: account.deviceId)
        }
        let tracks = playback.audioTracks ?? []
        let urls = tracks.compactMap { track -> URL? in
            guard let content = track.contentUrl else { return nil }
            return absClients[accountId]?.absoluteMediaURL(content, token: account.token)
        }
        guard !urls.isEmpty else {
            throw KavitaError.transport("Audiobookshelf did not return playable audio tracks.")
        }
        let starts: [Double] = {
            let fromTracks = tracks.prefix(urls.count).map { max(0, $0.startOffset ?? 0) }
            if fromTracks.count == urls.count { return Array(fromTracks) }
            return normalizedTrackStarts([], count: urls.count)
        }()
        let chapters: [AbsStoredChapter] = {
            if let stored = detailed.map(Self.storedChapters(from:)), !stored.isEmpty {
                return stored
            }
            return chaptersFromTrackStarts(starts, duration: playback.duration ?? detailed?.durationSeconds ?? 0)
        }()
        let remoteStart = playback.currentTime ?? playback.startTime ?? 0
        return (playback, urls, starts, chapters, fromStart ? 0 : remoteStart, playback.duration ?? detailed?.durationSeconds ?? 0)
    }

    private static func storedChapters(from item: AbsLibraryItem) -> [AbsStoredChapter] {
        let markers = item.media?.chapters ?? []
        if markers.count > 1 {
            return markers.map {
                AbsStoredChapter(title: $0.title?.isEmpty == false ? $0.title! : "Chapter \($0.id + 1)", start: max(0, $0.start))
            }
            .sorted { $0.start < $1.start }
        }
        let tracks = item.media?.tracks ?? []
        if tracks.count > 1 {
            return tracks.enumerated().map { index, track in
                AbsStoredChapter(
                    title: track.title?.isEmpty == false ? track.title! : "Track \(index + 1)",
                    start: max(0, track.startOffset ?? 0)
                )
            }
            .sorted { $0.start < $1.start }
        }
        let files = item.media?.audioFiles ?? []
        if files.count > 1 {
            var cursor: Double = 0
            var chapters: [AbsStoredChapter] = []
            for (index, file) in files.enumerated() {
                let title = file.metadata?.filename?.isEmpty == false
                    ? file.metadata!.filename!
                    : "Track \(index + 1)"
                chapters.append(AbsStoredChapter(title: title, start: cursor))
                cursor += max(0, file.duration ?? 0)
            }
            return chapters
        }
        return []
    }

    private func chaptersFromTrackStarts(_ starts: [Double], duration: Double) -> [AbsStoredChapter] {
        guard starts.count > 1 else { return [] }
        return starts.enumerated().map { index, start in
            AbsStoredChapter(title: "Track \(index + 1)", start: start)
        }
    }

    private func normalizedTrackStarts(_ starts: [Double], count: Int) -> [Double] {
        if starts.count == count { return starts }
        return (0..<count).map { _ in 0 }
    }

    func syncAbsProgress(
        accountId: String,
        itemId: String,
        sessionId: String?,
        currentTime: Double,
        duration: Double,
        listened: Double
    ) async {
        let finished = duration > 0 && currentTime >= duration - 1
        if AbsDownloadStore.item(itemId: itemId) != nil {
            try? AbsDownloadStore.updateProgress(
                itemId: itemId,
                currentTimeSeconds: currentTime,
                needsSync: true
            )
            absDownloads = AbsDownloadStore.loadAll()
        }
        guard isOnline, absClients[accountId] != nil else { return }
        try? await withAbsClient(accountId: accountId) {
            try await $0.syncProgress(
                itemId: itemId,
                currentTime: currentTime,
                duration: duration,
                isFinished: finished
            )
        }
        if let sessionId {
            try? await withAbsClient(accountId: accountId) {
                try await $0.syncSession(sessionId: sessionId, currentTime: currentTime, timeListening: listened)
            }
        }
        if finished || AbsDownloadStore.item(itemId: itemId) != nil {
            try? AbsDownloadStore.markSynced(itemId: itemId)
            absDownloads = AbsDownloadStore.loadAll()
        }
    }

    func closeAbsSession(accountId: String, sessionId: String) async {
        try? await withAbsClient(accountId: accountId) { try await $0.closeSession(sessionId: sessionId) }
    }

    func seriesPage(accountId: String, libraryId: Int, page: Int, pageSize: Int) async throws -> Page<Series> {
        try await withClient(accountId: accountId) { try await $0.series(in: libraryId, page: page, pageSize: pageSize) }
    }

    func volumes(accountId: String?, seriesId: Int) async throws -> [Volume] {
        try await withClient(accountId: accountId) { try await $0.volumes(seriesId: seriesId) }
    }

    func search(query: String) async throws -> [LibrarySearchResult] {
        var results: [LibrarySearchResult] = []
        var errors: [String] = []
        var seen = Set<String>()

        for account in accounts where account.kind == .kavita {
            do {
                let group = try await withClient(accountId: account.id) { try await $0.search(query: query) }
                let chapters = group.chapters ?? []
                let seriesHits = group.series ?? []

                // Prefer chapter/work rows. Resolve parent series so one-off folders
                // already covered by a chapter hit are not listed again as Series.
                var seriesCoveredByChapter = Set<Int>()
                if !chapters.isEmpty, !seriesHits.isEmpty {
                    for chapter in chapters {
                        if let parent = try? await withClient(accountId: account.id, {
                            try await $0.seriesForChapter(chapterId: chapter.id)
                        }) {
                            seriesCoveredByChapter.insert(parent.id)
                        }
                    }
                }

                for chapter in chapters {
                    let row = LibrarySearchResult(
                        accountId: account.id,
                        username: account.username,
                        sourceKind: account.kind,
                        libraryName: nil,
                        kind: .kavitaChapter(chapter)
                    )
                    guard seen.insert(row.id).inserted else { continue }
                    results.append(row)
                }

                for hit in seriesHits {
                    if seriesCoveredByChapter.contains(hit.seriesId) {
                        continue
                    }
                    if !hit.looksLikeSeries {
                        // Collapse single-item Kavita folders into the work itself.
                        if let chapter = try? await withClient(accountId: account.id, {
                            try await $0.continuePoint(seriesId: hit.seriesId)
                        }) {
                            let preferred = Self.chapterPreferringTitle(
                                chapter,
                                fallbackTitle: hit.displayName,
                                fallbackFormat: hit.format
                            )
                            let row = LibrarySearchResult(
                                accountId: account.id,
                                username: account.username,
                                sourceKind: account.kind,
                                libraryName: hit.libraryName,
                                kind: .kavitaChapter(preferred)
                            )
                            guard seen.insert(row.id).inserted else { continue }
                            results.append(row)
                            continue
                        }
                    } else {
                        let row = LibrarySearchResult(
                            accountId: account.id,
                            username: account.username,
                            sourceKind: account.kind,
                            libraryName: hit.libraryName,
                            kind: .kavitaSeries(hit)
                        )
                        guard seen.insert(row.id).inserted else { continue }
                        results.append(row)
                    }
                }
            } catch {
                errors.append("\(account.accountLabel): \(error.localizedDescription)")
            }
        }

        for account in accounts where account.kind == .audiobookshelf {
            do {
                let libraries = try await withAbsClient(accountId: account.id) { try await $0.libraries() }
                for library in libraries {
                    let items = try await withAbsClient(accountId: account.id) {
                        try await $0.search(libraryId: library.id, query: query, limit: 24)
                    }
                    for item in items {
                        let row = LibrarySearchResult(
                            accountId: account.id,
                            username: account.username,
                            sourceKind: account.kind,
                            libraryName: library.name,
                            kind: .abs(item)
                        )
                        guard seen.insert(row.id).inserted else { continue }
                        results.append(row)
                    }
                }
            } catch {
                errors.append("\(account.accountLabel): \(error.localizedDescription)")
            }
        }

        if results.isEmpty, let first = errors.first {
            throw KavitaError.transport(first)
        }
        return results
    }

    /// Prefer a friendly title (series name) when Kavita's chapter title is empty/generic.
    private static func chapterPreferringTitle(
        _ chapter: Chapter,
        fallbackTitle: String?,
        fallbackFormat: MangaFormat? = nil
    ) -> Chapter {
        let current = chapter.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let looksGeneric = current.isEmpty
            || current == "Chapter"
            || current.hasPrefix("Chapter ")
            || current.hasPrefix("Special")
        let titleName: String? = {
            guard looksGeneric, !fallback.isEmpty, fallback.caseInsensitiveCompare(current) != .orderedSame else {
                return chapter.titleName
            }
            return fallback
        }()
        let files: [MangaFile]? = {
            if chapter.resolvedFormat != .unknown { return chapter.files }
            guard let fallbackFormat, fallbackFormat != .unknown else { return chapter.files }
            if var existing = chapter.files, let first = existing.first {
                existing[0] = MangaFile(
                    id: first.id,
                    pages: first.pages,
                    format: fallbackFormat,
                    koreaderHash: first.koreaderHash
                )
                return existing
            }
            return [MangaFile(id: chapter.id, pages: chapter.pages, format: fallbackFormat)]
        }()
        guard titleName != chapter.titleName || files != chapter.files else {
            return chapter
        }
        return Chapter(
            id: chapter.id,
            number: chapter.number,
            title: chapter.title,
            titleName: titleName,
            pages: chapter.pages,
            pagesRead: chapter.pagesRead,
            isSpecial: chapter.isSpecial,
            volumeId: chapter.volumeId,
            files: files,
            minNumber: chapter.minNumber,
            range: chapter.range,
            summary: chapter.summary,
            releaseDate: chapter.releaseDate,
            isbn: chapter.isbn,
            language: chapter.language,
            ageRating: chapter.ageRating,
            publicationStatus: chapter.publicationStatus,
            writers: chapter.writers,
            publishers: chapter.publishers,
            genres: chapter.genres,
            tags: chapter.tags,
            volumeTitle: chapter.volumeTitle
        )
    }

    func recordSearchOpen(_ entry: RecentSearchEntry) {
        recentSearches = RecentSearchStore.record(entry)
    }

    func removeRecentSearch(id: String) {
        recentSearches = RecentSearchStore.remove(id: id)
    }

    func clearRecentSearches() {
        RecentSearchStore.clear()
        recentSearches = []
    }

    func requestSearchFocus() {
        searchFocusNonce &+= 1
    }

    func seriesForSearchHit(accountId: String, hit: SearchHit) async throws -> Series {
        try await withClient(accountId: accountId) { try await $0.series(id: hit.seriesId) }
    }

    func seriesAndChapterForSearchChapter(accountId: String, chapter: Chapter) async throws -> (Series, Chapter) {
        let series = try await withClient(accountId: accountId) { try await $0.seriesForChapter(chapterId: chapter.id) }
        let fresh = (try? await withClient(accountId: accountId) { try await $0.chapter(id: chapter.id) }) ?? chapter
        return (series, fresh)
    }

    func seriesForRecent(_ entry: RecentSearchEntry) async throws -> Series {
        guard entry.kind == .kavitaSeries, let seriesId = Int(entry.entityId) else {
            throw KavitaError.transport("That recent title isn’t a Kavita series.")
        }
        return try await withClient(accountId: entry.accountId) { try await $0.series(id: seriesId) }
    }

    func seriesAndChapterForRecent(_ entry: RecentSearchEntry) async throws -> (Series, Chapter) {
        guard entry.kind == .kavitaChapter, let chapterId = Int(entry.entityId) else {
            throw KavitaError.transport("That recent title isn’t a Kavita work.")
        }
        let series = try await withClient(accountId: entry.accountId) { try await $0.seriesForChapter(chapterId: chapterId) }
        let chapter = try await withClient(accountId: entry.accountId) { try await $0.chapter(id: chapterId) }
        return (series, chapter)
    }

    func continueReading(_ item: SourcedSeries) async {
        do {
            let chapter = try await chapterForContinue(accountId: item.accountId, seriesId: item.series.id)
            open(chapter: chapter, series: item.series, accountId: item.accountId)
        } catch {
            homeError = error.localizedDescription
        }
    }

    func chapterForContinue(accountId: String, seriesId: Int) async throws -> Chapter {
        try await withClient(accountId: accountId) { try await $0.continuePoint(seriesId: seriesId) }
    }

    func open(chapter: Chapter, series: Series, accountId: String?, fromStart: Bool = false, forcedPage: Int? = nil) {
        activeReader = makeLaunch(
            accountId: accountId,
            chapter: chapter,
            seriesId: series.id,
            libraryId: series.resolvedLibraryId,
            seriesTitle: series.displayName,
            formatFallback: series.resolvedFormat,
            fromStart: fromStart,
            forcedPage: forcedPage
        )
    }

    func makeLaunch(
        accountId: String? = nil,
        chapter: Chapter,
        seriesId: Int,
        libraryId: Int,
        seriesTitle: String,
        formatFallback: MangaFormat,
        fromStart: Bool = false,
        forcedPage: Int? = nil
    ) -> ReaderLaunch {
        let format = chapter.resolvedFormat == .unknown ? formatFallback : chapter.resolvedFormat
        readerSyncError = nil
        return ReaderLaunch(
            accountId: accountId ?? session?.id,
            chapterId: chapter.id,
            seriesId: seriesId,
            volumeId: chapter.volumeId ?? 0,
            libraryId: libraryId,
            title: chapter.displayTitle,
            seriesTitle: seriesTitle,
            format: format,
            koreaderHash: chapter.koreaderHash,
            pageCount: chapter.pageCount,
            beginAtStart: fromStart,
            forcedPage: forcedPage
        )
    }

    func chapter(accountId: String?, id: Int) async throws -> Chapter {
        try await withClient(accountId: accountId) { try await $0.chapter(id: id) }
    }

    func seriesMetadata(accountId: String?, seriesId: Int) async throws -> SeriesMetadata {
        try await withClient(accountId: accountId) { try await $0.seriesMetadata(seriesId: seriesId) }
    }

    func seriesBookmarks(accountId: String?, seriesId: Int) async throws -> [PageBookmark] {
        try await withClient(accountId: accountId) { try await $0.bookmarks(seriesId: seriesId) }
    }

    func addBookmark(accountId: String?, seriesId: Int, volumeId: Int, chapterId: Int, page: Int) async throws {
        try await withClient(accountId: accountId) {
            try await $0.addBookmark(seriesId: seriesId, volumeId: volumeId, chapterId: chapterId, page: page)
        }
    }

    func removeBookmark(accountId: String?, _ bookmark: PageBookmark) async throws {
        try await withClient(accountId: accountId) { try await $0.removeBookmark(bookmark) }
    }

    func markChapterRead(accountId: String, seriesId: Int, chapterId: Int) async throws {
        try await withClient(accountId: accountId) { try await $0.markChapterRead(seriesId: seriesId, chapterId: chapterId) }
    }

    func markChapterUnread(accountId: String, seriesId: Int, chapterId: Int) async throws {
        try await withClient(accountId: accountId) {
            try await $0.markChaptersUnread(seriesId: seriesId, chapterIds: [chapterId])
        }
    }

    func isDownloading(chapterId: Int) -> Bool {
        downloadingChapterIds.contains(chapterId)
    }

    func downloadProgress(chapterId: Int) -> Double? {
        downloadProgressById["chapter:\(chapterId)"]
    }

    /// Starts a chapter download, or cancels it if one is already running for this chapter.
    func toggleChapterDownload(_ chapter: Chapter, series: Series, accountId: String) {
        let activeId = "chapter:\(chapter.id)"
        if downloadTasks[activeId] != nil || downloadingChapterIds.contains(chapter.id) {
            cancelChapterDownload(chapterId: chapter.id)
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.performChapterDownload(chapter, series: series, accountId: accountId, activeId: activeId)
            } catch is CancellationError {
                // Cancelled by the user.
            } catch {
                // Call sites that need errors still use downloadChapter.
            }
        }
        downloadTasks[activeId] = task
    }

    func cancelChapterDownload(chapterId: Int) {
        let activeId = "chapter:\(chapterId)"
        downloadTasks[activeId]?.cancel()
        downloadTasks[activeId] = nil
        setChapterDownloading(chapterId, false)
        endActiveDownload(id: activeId)
    }

    func cancelActiveDownload(_ download: ActiveDownload) {
        switch download.kind {
        case .chapter(let id, _, _):
            cancelChapterDownload(chapterId: id)
        case .abs(let itemId):
            cancelAbsDownload(itemId: itemId)
        }
    }

    @discardableResult
    func downloadChapter(_ chapter: Chapter, series: Series, accountId: String) async throws -> DownloadItem {
        let activeId = "chapter:\(chapter.id)"
        if downloadTasks[activeId] != nil || downloadingChapterIds.contains(chapter.id) {
            cancelChapterDownload(chapterId: chapter.id)
            throw CancellationError()
        }
        return try await performChapterDownload(chapter, series: series, accountId: accountId, activeId: activeId)
    }

    private func performChapterDownload(
        _ chapter: Chapter,
        series: Series,
        accountId: String,
        activeId: String
    ) async throws -> DownloadItem {
        guard !downloadingChapterIds.contains(chapter.id) else {
            if let existing = DownloadStore.item(chapterId: chapter.id) { return existing }
            throw KavitaError.transport("That download is already in progress.")
        }
        setChapterDownloading(chapter.id, true)
        beginActiveDownload(
            ActiveDownload(
                id: activeId,
                kind: .chapter(id: chapter.id, seriesId: series.id, volumeId: chapter.volumeId),
                accountId: accountId,
                title: chapter.displayTitle,
                subtitle: series.displayName,
                progress: 0
            )
        )
        defer {
            setChapterDownloading(chapter.id, false)
            downloadTasks[activeId] = nil
            endActiveDownload(id: activeId)
        }

        try Task.checkCancellation()
        var pageIndex = max(0, chapter.pagesReadCount)
        var scroll: String?
        if isOnline {
            let launch = makeLaunch(
                accountId: accountId,
                chapter: chapter,
                seriesId: series.id,
                libraryId: series.resolvedLibraryId,
                seriesTitle: series.displayName,
                formatFallback: series.resolvedFormat
            )
            let position = await resumePosition(for: launch)
            pageIndex = position.pageIndex
            scroll = position.bookScrollId
        }
        try Task.checkCancellation()
        let file = try await withClient(accountId: accountId) {
            try await $0.downloadChapter(chapterId: chapter.id) { [weak self] fraction in
                Task { @MainActor in
                    self?.updateActiveDownload(id: activeId, progress: fraction)
                }
            }
        }
        try Task.checkCancellation()
        let label = account(id: accountId)?.accountLabel
        let item = try DownloadStore.save(
            chapter: chapter,
            series: series,
            file: file,
            pageIndex: pageIndex,
            bookScrollId: scroll,
            accountId: accountId,
            accountLabel: label
        )
        downloads = DownloadStore.loadAll()
        return item
    }

    private func setAbsDownloading(_ itemId: String, _ isDownloading: Bool) {
        var next = downloadingAbsItemIds
        if isDownloading {
            next.insert(itemId)
        } else {
            next.remove(itemId)
        }
        downloadingAbsItemIds = next
    }

    private func setChapterDownloading(_ chapterId: Int, _ isDownloading: Bool) {
        var next = downloadingChapterIds
        if isDownloading {
            next.insert(chapterId)
        } else {
            next.remove(chapterId)
        }
        downloadingChapterIds = next
    }

    private func beginActiveDownload(_ download: ActiveDownload) {
        var next = activeDownloads.filter { $0.id != download.id }
        next.insert(download, at: 0)
        activeDownloads = next
        var progress = downloadProgressById
        progress[download.id] = download.progress
        downloadProgressById = progress
    }

    private func updateActiveDownload(id: String, progress: Double) {
        let clamped = min(max(progress, 0), 1)
        var progressMap = downloadProgressById
        progressMap[id] = clamped
        downloadProgressById = progressMap
        guard let index = activeDownloads.firstIndex(where: { $0.id == id }) else { return }
        var next = activeDownloads
        next[index].progress = clamped
        activeDownloads = next
    }

    private func endActiveDownload(id: String) {
        activeDownloads = activeDownloads.filter { $0.id != id }
        var progress = downloadProgressById
        progress[id] = nil
        downloadProgressById = progress
    }

    func removeDownload(_ item: DownloadItem) throws {
        try DownloadStore.remove(item)
        downloads = DownloadStore.loadAll()
    }

    func removeDownload(chapterId: Int) throws {
        guard let item = DownloadStore.item(chapterId: chapterId) else { return }
        try removeDownload(item)
    }

    func isDownloaded(chapterId: Int) -> Bool {
        downloads.contains { $0.chapterId == chapterId }
    }

    func openDownload(_ item: DownloadItem) {
        do {
            let launch = try makeLaunch(from: item)
            activeReader = launch
            readerSyncError = nil
        } catch {
            homeError = error.localizedDescription
        }
    }

    private func makeLaunch(from item: DownloadItem) throws -> ReaderLaunch {
        let fileURL = DownloadStore.fileURL(for: item)
        let lower = item.filename.lowercased()
        // Prefer the file extension so a mis-tagged EPUB still opens as a book.
        let kind: ReadingKind
        if lower.hasSuffix(".epub") {
            kind = .epub
        } else if lower.hasSuffix(".pdf") {
            kind = .pdf
        } else {
            kind = ReadingKind.kind(for: item.format)
        }
        let startPage = min(max(0, item.pageIndex), max(item.pageCount, 1) - 1)
        switch kind {
        case .pdf:
            return ReaderLaunch(
                accountId: item.accountId,
                chapterId: item.chapterId,
                seriesId: item.seriesId,
                volumeId: item.volumeId,
                libraryId: item.libraryId,
                title: item.title,
                seriesTitle: item.seriesTitle,
                format: .pdf,
                koreaderHash: item.koreaderHash,
                pageCount: max(item.pageCount, 1),
                forcedPage: startPage,
                localFileURL: fileURL
            )
        case .images:
            guard lower.hasSuffix(".zip") || lower.hasSuffix(".cbz") || isZipFile(fileURL) else {
                throw KavitaError.transport("This comic download isn’t a ZIP/CBZ Shelf can open offline.")
            }
            let pages = try LocalArchive.extractImagePages(
                from: fileURL,
                into: DownloadStore.pagesDirectory(for: item.chapterId)
            )
            return ReaderLaunch(
                accountId: item.accountId,
                chapterId: item.chapterId,
                seriesId: item.seriesId,
                volumeId: item.volumeId,
                libraryId: item.libraryId,
                title: item.title,
                seriesTitle: item.seriesTitle,
                format: item.format,
                koreaderHash: item.koreaderHash,
                pageCount: pages.count,
                forcedPage: min(startPage, max(pages.count, 1) - 1),
                localPageURLs: pages
            )
        case .epub:
            let book = try LocalEpub.extract(
                from: fileURL,
                into: DownloadStore.epubDirectory(for: item.chapterId)
            )
            let count = max(book.spineFiles.count, 1)
            return ReaderLaunch(
                accountId: item.accountId,
                chapterId: item.chapterId,
                seriesId: item.seriesId,
                volumeId: item.volumeId,
                libraryId: item.libraryId,
                title: item.title,
                seriesTitle: item.seriesTitle,
                format: .epub,
                koreaderHash: item.koreaderHash,
                pageCount: count,
                forcedPage: min(startPage, count - 1),
                localFileURL: fileURL,
                localEpubSpine: book.spineFiles,
                localEpubRoot: book.rootURL
            )
        }
    }

    func syncDownloadProgressToServer() async {
        guard isKavitaSession else { return }
        let pending = DownloadStore.loadAll().filter(\.needsSync)
        guard !pending.isEmpty, isOnline, hasKavitaAccounts else { return }
        var remainingErrors: [String] = []
        for item in pending {
            var pageCount = max(item.pageCount, 1)
            var pageIndex = min(max(0, item.pageIndex), pageCount - 1)
            // Map local EPUB spine progress onto Kavita’s page count when they differ.
            if ReadingKind.kind(for: item.format) == .epub,
               let info = try? await withClient(accountId: item.accountId, { try await $0.bookInfo(chapterId: item.chapterId) }),
               let serverPages = info.pages, serverPages > 0 {
                if pageCount > 1, serverPages != pageCount {
                    let ratio = Double(pageIndex) / Double(pageCount - 1)
                    pageIndex = Int((ratio * Double(serverPages - 1)).rounded())
                }
                pageCount = serverPages
                pageIndex = min(max(0, pageIndex), max(pageCount - 1, 0))
            }
            let launch = ReaderLaunch(
                accountId: item.accountId,
                chapterId: item.chapterId,
                seriesId: item.seriesId,
                volumeId: item.volumeId,
                libraryId: item.libraryId,
                title: item.title,
                seriesTitle: item.seriesTitle,
                format: item.format,
                koreaderHash: item.koreaderHash,
                pageCount: pageCount
            )
            readerSyncError = nil
            await pushProgress(
                for: launch,
                pageIndex: pageIndex,
                pageCount: pageCount,
                bookScrollId: item.bookScrollId,
                keepScroll: item.bookScrollId != nil
            )
            if let error = readerSyncError {
                remainingErrors.append(error)
            } else {
                try? DownloadStore.markSynced(chapterId: item.chapterId)
            }
        }
        downloads = DownloadStore.loadAll()
        readerSyncError = remainingErrors.first
        if remainingErrors.isEmpty {
            await refreshHome()
        }
    }

    /// Continue Reading thumbnail progress, preferring in-progress download progress when present.
    func continueProgressFraction(for item: SourcedSeries) -> Double? {
        let series = item.series
        if let download = downloads.first(where: {
            $0.seriesId == series.id && ($0.accountId == nil || $0.accountId == item.accountId)
        }), download.pageCount > 0 {
            let local = min(1, Double(download.pageIndex + 1) / Double(max(download.pageCount, 1)))
            if let server = series.progressFraction {
                // While local edits are pending, trust local; otherwise take the farther position.
                return download.needsSync ? local : max(server, local)
            }
            return local
        }
        return series.progressFraction
    }

    /// Continue Listening thumbnail progress, preferring offline download position when present.
    func continueListeningProgressFraction(for entry: SourcedListeningItem) -> Double? {
        let item = entry.item
        if let download = absDownloads.first(where: {
            $0.itemId == item.id && $0.accountId == entry.accountId
        }), download.durationSeconds > 1 {
            let local = min(1, max(0, download.currentTimeSeconds / download.durationSeconds))
            if let server = item.progressFraction {
                return download.needsSync ? local : max(server, local)
            }
            return local > 0 ? local : nil
        }
        return item.progressFraction
    }

    private func isZipFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = try? handle.read(upToCount: 4) ?? Data()
        return prefix == Data([0x50, 0x4b, 0x03, 0x04])
    }

    private func offlineAwareMessage(for error: Error) -> String {
        if !isOnline {
            return "You’re offline. Open Downloads to read saved chapters."
        }
        let text = error.localizedDescription
        if text.localizedCaseInsensitiveContains("offline")
            || text.localizedCaseInsensitiveContains("network")
            || text.localizedCaseInsensitiveContains("internet")
            || text.localizedCaseInsensitiveContains("timed out")
            || text.localizedCaseInsensitiveContains("could not connect") {
            return "Can’t reach Kavita right now. Open Downloads for saved chapters."
        }
        return text
    }

    func open(hit: SourcedSearchHit) async throws {
        let series = try await withClient(accountId: hit.accountId) { try await $0.series(id: hit.hit.seriesId) }
        let chapter = try await withClient(accountId: hit.accountId) { try await $0.continuePoint(seriesId: series.id) }
        open(chapter: chapter, series: series, accountId: hit.accountId)
    }

    func prepare(_ launch: ReaderLaunch) async throws -> ReaderLaunch {
        if launch.isLocal {
            var updated = launch
            if let pages = launch.localPageURLs, !pages.isEmpty {
                updated.pageCount = pages.count
            }
            if let spine = launch.localEpubSpine, !spine.isEmpty {
                updated.pageCount = spine.count
            }
            return updated
        }
        var updated = launch
        if ReadingKind.kind(for: launch.format) == .epub {
            let info = try await withClient(accountId: launch.accountId) { try await $0.bookInfo(chapterId: launch.chapterId) }
            if let pages = info.pages, pages > 0 {
                updated.pageCount = pages
            }
            if updated.format == .unknown, let format = info.seriesFormat {
                updated.format = format
            }
            return updated
        }
        let info = try await withClient(accountId: launch.accountId) { try await $0.chapterInfo(chapterId: launch.chapterId) }
        if let pages = info.pages, pages > 0 {
            updated.pageCount = pages
        }
        if updated.format == .unknown, let format = info.seriesFormat {
            updated.format = format
        }
        return updated
    }

    func localEpubPage(for launch: ReaderLaunch, page: Int) throws -> (fileURL: URL, rootURL: URL) {
        guard let spine = launch.localEpubSpine, page >= 0, page < spine.count else {
            throw KavitaError.transport("That EPUB page isn’t in the downloaded spine.")
        }
        let root = launch.localEpubRoot ?? spine[page].deletingLastPathComponent()
        return (spine[page], root)
    }

    func resumePosition(for launch: ReaderLaunch) async -> DecodedKoreaderPosition {
        // Prefer saved download progress while offline, when reading the local file,
        // or when offline edits still need to sync back to Kavita.
        if let local = DownloadStore.item(chapterId: launch.chapterId),
           launch.isLocal || !isOnline || local.needsSync {
            return DecodedKoreaderPosition(pageIndex: local.pageIndex, bookScrollId: local.bookScrollId)
        }
        if launch.isLocal {
            return DecodedKoreaderPosition(pageIndex: launch.forcedPage ?? 0)
        }
        guard isOnline else {
            if let local = DownloadStore.item(chapterId: launch.chapterId) {
                return DecodedKoreaderPosition(pageIndex: local.pageIndex, bookScrollId: local.bookScrollId)
            }
            return DecodedKoreaderPosition(pageIndex: 0)
        }
        do {
            if let hash = launch.koreaderHash,
               let book = try await withClient(accountId: launch.accountId, { try await $0.koreaderProgress(hash: hash) }),
               let raw = book.progress,
               let decoded = KoreaderProgress.decode(raw) {
                return decoded
            }
            let progress = try await withClient(accountId: launch.accountId) { try await $0.progress(chapterId: launch.chapterId) }
            return DecodedKoreaderPosition(pageIndex: progress.pageNum ?? 0, bookScrollId: progress.bookScrollId)
        } catch {
            return DecodedKoreaderPosition(pageIndex: 0)
        }
    }

    func savePosition(for launch: ReaderLaunch, pageIndex: Int, pageCount: Int, bookScrollId: String?, keepScroll: Bool) async {
        let scroll = keepScroll ? bookScrollId : nil
        let hasDownload = DownloadStore.item(chapterId: launch.chapterId) != nil || launch.isLocal
        if hasDownload {
            // Persist offline first so a dropped connection still keeps the place.
            try? DownloadStore.updateProgress(
                chapterId: launch.chapterId,
                pageIndex: pageIndex,
                pageCount: pageCount,
                bookScrollId: scroll,
                needsSync: true
            )
            downloads = DownloadStore.loadAll()
        }
        guard isOnline else { return }
        await pushProgress(
            for: launch,
            pageIndex: pageIndex,
            pageCount: pageCount,
            bookScrollId: bookScrollId,
            keepScroll: keepScroll
        )
        if readerSyncError == nil, DownloadStore.item(chapterId: launch.chapterId) != nil {
            try? DownloadStore.markSynced(chapterId: launch.chapterId)
            downloads = DownloadStore.loadAll()
        } else if readerSyncError != nil, hasDownload {
            // Keep needsSync so the next reconnect retries.
            try? DownloadStore.updateProgress(
                chapterId: launch.chapterId,
                pageIndex: pageIndex,
                pageCount: pageCount,
                bookScrollId: scroll,
                needsSync: true
            )
            downloads = DownloadStore.loadAll()
        }
    }

    private func pushProgress(
        for launch: ReaderLaunch,
        pageIndex: Int,
        pageCount: Int,
        bookScrollId: String?,
        keepScroll: Bool
    ) async {
        let stored = KoreaderProgress.storedPageIndex(currentIndex: pageIndex, pageCount: pageCount)
        let scroll = keepScroll ? bookScrollId : nil
        do {
            let deviceId = self.account(id: launch.accountId)?.deviceId ?? self.session?.deviceId ?? "shelf"
            try await withClient(accountId: launch.accountId) { client in
                if let hash = launch.koreaderHash {
                    let encoded = KoreaderProgress.encode(pageIndex: stored, format: launch.format, bookScrollId: scroll)
                    let payload = KoreaderProgress.payload(
                        documentHash: hash,
                        deviceId: deviceId,
                        progress: encoded,
                        pageIndex: stored,
                        pageCount: max(pageCount, 1)
                    )
                    try await client.saveKoreaderProgress(payload)
                } else {
                    try await client.saveProgress(
                        volumeId: launch.volumeId,
                        chapterId: launch.chapterId,
                        pageNum: stored,
                        seriesId: launch.seriesId,
                        libraryId: launch.libraryId,
                        bookScrollId: launch.format == .epub ? scroll : nil
                    )
                }
            }
        } catch {
            // Keep local/download progress; don’t interrupt page turns with a modal.
            // A later save, reconnect, or app activation retries via needsSync.
        }
    }

    func adjacentLaunch(after launch: ReaderLaunch, forward: Bool) async throws -> ReaderLaunch? {
        let identifier = try await withClient(accountId: launch.accountId) { client in
            forward
                ? try await client.nextChapter(seriesId: launch.seriesId, volumeId: launch.volumeId, chapterId: launch.chapterId)
                : try await client.previousChapter(seriesId: launch.seriesId, volumeId: launch.volumeId, chapterId: launch.chapterId)
        }
        guard identifier > 0, identifier != launch.chapterId else { return nil }
        let chapter = try await withClient(accountId: launch.accountId) { try await $0.chapter(id: identifier) }
        return launch.replacing(chapter: chapter, seriesTitle: launch.seriesTitle)
    }

    func bookPage(accountId: String?, chapterId: Int, page: Int) async throws -> String {
        let key = "\(accountId ?? "default"):\(chapterId):\(page)" as NSString
        if let cached = bookPages.object(forKey: key) {
            return cached as String
        }
        let fragment = try await withClient(accountId: accountId) { try await $0.bookPage(chapterId: chapterId, page: page) }
        bookPages.setObject(fragment as NSString, forKey: key)
        return fragment
    }

    func prefetchBookPages(accountId: String?, chapterId: Int, around page: Int, pageCount: Int, radius: Int = 4) {
        bookPrefetchTask?.cancel()
        let count = max(pageCount, 1)
        bookPrefetchTask = Task { [weak self] in
            guard let self else { return }
            var offsets: [Int] = []
            for distance in 1...max(radius, 1) {
                offsets.append(distance)
                offsets.append(-distance)
            }
            for offset in offsets {
                if Task.isCancelled { return }
                let target = page + offset
                guard target >= 0, target < count else { continue }
                let fragment = try? await self.bookPage(accountId: accountId, chapterId: chapterId, page: target)
                if let fragment {
                    await self.prefetchEpubResources(accountId: accountId, in: fragment)
                }
            }
            if let current = try? await self.bookPage(accountId: accountId, chapterId: chapterId, page: page) {
                await self.prefetchEpubResources(accountId: accountId, in: current)
            }
        }
    }

    func makeEpubResourceHandler(accountId: String?) -> EpubResourceSchemeHandler {
        EpubResourceSchemeHandler(
            cache: epubResources,
            transportScheme: epubScheme(accountId: accountId),
            loader: { [weak self] url in
                guard let self else { throw KavitaError.unauthorized("Signed out") }
                return try await self.loadEpubResource(accountId: accountId, url)
            }
        )
    }

    func loadEpubResource(accountId: String?, _ url: URL) async throws -> (Data, String?) {
        let data = try await withClient(accountId: accountId) { try await $0.data(from: url) }
        let mime = EpubResourceSchemeHandler.guessMIMEType(for: url)
        return (data, mime)
    }

    private func prefetchEpubResources(accountId: String?, in fragment: String) async {
        let html = EpubHTML.document(from: fragment)
        guard let regex = try? NSRegularExpression(
            pattern: #"shelf-epub://([^"'\)\s]+)"#,
            options: [.caseInsensitive]
        ) else {
            return
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: range)
        let transport = epubScheme(accountId: accountId)
        for match in matches {
            if Task.isCancelled { return }
            guard let urlRange = Range(match.range, in: html) else { continue }
            let shelfString = String(html[urlRange])
            guard let shelfURL = URL(string: shelfString) else { continue }
            if epubResources.object(forKey: shelfURL as NSURL) != nil { continue }
            guard let remote = EpubResourceSchemeHandler.remoteURL(from: shelfURL, transportScheme: transport) else {
                continue
            }
            if let (data, mime) = try? await loadEpubResource(accountId: accountId, remote) {
                epubResources.setObject(
                    EpubResourceSchemeHandler.CacheEntry(data: data as NSData, mimeType: mime ?? "application/octet-stream"),
                    forKey: shelfURL as NSURL
                )
            }
        }
    }

    func bookChapters(accountId: String?, chapterId: Int) async throws -> [BookChapterItem] {
        try await withClient(accountId: accountId) { try await $0.bookChapters(chapterId: chapterId) }
    }

    func pdfData(accountId: String?, chapterId: Int, localFileURL: URL? = nil) async throws -> Data {
        if let localFileURL {
            return try Data(contentsOf: localFileURL)
        }
        return try await withClient(accountId: accountId) { client in
            let apiKey = await client.currentAPIKey
            guard let url = client.pdfURL(chapterId: chapterId, apiKey: apiKey) else {
                throw KavitaError.invalidServerURL
            }
            return try await client.data(from: url)
        }
    }

    func pageImage(accountId: String?, chapterId: Int, page: Int, localPageURLs: [URL]? = nil) async -> UIImage? {
        if let localPageURLs {
            guard page >= 0, page < localPageURLs.count else { return nil }
            let url = localPageURLs[page]
            if let cached = images.object(forKey: url as NSURL) {
                return cached
            }
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
            images.setObject(image, forKey: url as NSURL)
            return image
        }
        do {
            return try await withClient(accountId: accountId) { client in
                let apiKey = await client.currentAPIKey
                guard let url = client.readerPageURL(chapterId: chapterId, page: page, apiKey: apiKey) else { return nil }
                if let cached = self.images.object(forKey: url as NSURL) {
                    return cached
                }
                let data = try await client.data(from: url)
                guard let image = UIImage(data: data) else { return nil }
                self.images.setObject(image, forKey: url as NSURL)
                return image
            }
        } catch {
            return nil
        }
    }

    func prefetchPageImages(
        accountId: String?,
        chapterId: Int,
        around page: Int,
        pageCount: Int,
        localPageURLs: [URL]?,
        radius: Int = 4
    ) {
        guard localPageURLs == nil else { return }
        imagePrefetchTask?.cancel()
        let count = max(pageCount, 1)
        imagePrefetchTask = Task { [weak self] in
            guard let self else { return }
            var offsets: [Int] = []
            for distance in 1...max(radius, 1) {
                offsets.append(distance)
                offsets.append(-distance)
            }
            for offset in offsets {
                if Task.isCancelled { return }
                let target = page + offset
                guard target >= 0, target < count else { continue }
                _ = await self.pageImage(accountId: accountId, chapterId: chapterId, page: target, localPageURLs: nil)
            }
        }
    }

    func coverImage(accountId: String?, seriesId: Int) async -> UIImage? {
        await remoteImage(accountId: accountId) { client, apiKey in
            client.seriesCoverURL(seriesId: seriesId, apiKey: apiKey)
        }
    }

    func libraryImage(accountId: String?, libraryId: Int) async -> UIImage? {
        await remoteImage(accountId: accountId) { client, apiKey in
            client.libraryCoverURL(libraryId: libraryId, apiKey: apiKey)
        }
    }

    func chapterImage(accountId: String?, chapterId: Int) async -> UIImage? {
        await remoteImage(accountId: accountId) { client, apiKey in
            client.chapterCoverURL(chapterId: chapterId, apiKey: apiKey)
        }
    }

    func volumeImage(accountId: String?, volumeId: Int) async -> UIImage? {
        await remoteImage(accountId: accountId) { client, apiKey in
            client.volumeCoverURL(volumeId: volumeId, apiKey: apiKey)
        }
    }

    func epubScheme(accountId: String?) -> String {
        let account = account(id: accountId) ?? session
        guard let server = account?.serverURL, let address = try? ServerAddress(userInput: server) else {
            return "https"
        }
        return address.origin.scheme ?? "https"
    }

    private func remoteImage(accountId: String?, _ makeURL: (KavitaClient, String) -> URL?) async -> UIImage? {
        do {
            return try await withClient(accountId: accountId) { client in
                let apiKey = await client.currentAPIKey
                guard let url = makeURL(client, apiKey) else { return nil }
                if let cached = self.images.object(forKey: url as NSURL) {
                    return cached
                }
                let data = try await client.data(from: url)
                guard let image = UIImage(data: data) else { return nil }
                self.images.setObject(image, forKey: url as NSURL)
                return image
            }
        } catch {
            return nil
        }
    }

    private struct AccountHomeSlice {
        var accountLabel: String
        var libraries: [SourcedLibrary]
        var onDeck: [SourcedSeries]
        var listening: [SourcedListeningItem]
        var error: String?
    }

    private func fetchHomeSlice(for account: StoredSession) async -> AccountHomeSlice {
        let label = account.accountLabel
        do {
            switch account.kind {
            case .kavita:
                let libs = try await withClient(accountId: account.id) { try await $0.libraries() }
                let deck = try await withClient(accountId: account.id) {
                    try await $0.onDeck(libraryId: 0, page: 1, pageSize: 20)
                }.items
                return AccountHomeSlice(
                    accountLabel: label,
                    libraries: libs.map {
                        SourcedLibrary(accountId: account.id, accountLabel: label, kind: .kavita, kavita: $0, abs: nil)
                    },
                    onDeck: deck.map {
                        SourcedSeries(
                            accountId: account.id,
                            accountLabel: label,
                            username: account.username,
                            series: $0
                        )
                    },
                    listening: [],
                    error: nil
                )
            case .audiobookshelf:
                let libs = try await withAbsClient(accountId: account.id) { try await $0.libraries() }
                    .filter(\.isBookLibrary)
                let libraryNames = Dictionary(uniqueKeysWithValues: libs.map { ($0.id, $0.name) })
                let listening = try await withAbsClient(accountId: account.id) { try await $0.itemsInProgress(limit: 25) }
                return AccountHomeSlice(
                    accountLabel: label,
                    libraries: libs.map {
                        SourcedLibrary(accountId: account.id, accountLabel: label, kind: .audiobookshelf, kavita: nil, abs: $0)
                    },
                    onDeck: [],
                    listening: listening.map { item in
                        let libraryId = item.libraryId ?? ""
                        return SourcedListeningItem(
                            accountId: account.id,
                            accountLabel: label,
                            username: account.username,
                            libraryName: libraryNames[libraryId],
                            item: item
                        )
                    },
                    error: nil
                )
            }
        } catch {
            return AccountHomeSlice(
                accountLabel: label,
                libraries: [],
                onDeck: [],
                listening: [],
                error: offlineAwareMessage(for: error)
            )
        }
    }

    private func account(id: String?) -> StoredSession? {
        guard let id else { return nil }
        return accounts.first(where: { $0.id == id }) ?? (session?.id == id ? session : nil)
    }

    private func requireAccount(id: String) throws -> StoredSession {
        guard let account = account(id: id) else {
            throw KavitaError.unauthorized("That source is no longer signed in.")
        }
        return account
    }

    private func resolvedKavitaAccountId(_ explicit: String?) -> String? {
        if let explicit, accounts.contains(where: { $0.id == explicit && $0.kind == .kavita }) {
            return explicit
        }
        if let session, session.kind == .kavita { return session.id }
        return accounts.first(where: { $0.kind == .kavita })?.id
    }

    private func withClient<T>(accountId: String? = nil, _ work: (KavitaClient) async throws -> T) async throws -> T {
        guard let id = resolvedKavitaAccountId(accountId),
              let client = kavitaClients[id] else {
            throw KavitaError.unauthorized("Sign in to Kavita.")
        }
        do {
            return try await work(client)
        } catch KavitaError.unauthorized {
            try await refreshSession(accountId: id)
            guard let refreshed = kavitaClients[id] else {
                throw KavitaError.unauthorized("Sign in to Kavita.")
            }
            return try await work(refreshed)
        }
    }

    private func withAbsClient<T>(accountId: String, _ work: (AudiobookshelfClient) async throws -> T) async throws -> T {
        guard let client = absClients[accountId] else {
            throw KavitaError.unauthorized("Sign in to Audiobookshelf.")
        }
        return try await work(client)
    }

    private func refreshSession(accountId: String) async throws {
        if let authRefresh {
            try await authRefresh.value
            return
        }
        let task = Task { @MainActor in
            try await self.refreshOrLogin(accountId: accountId)
        }
        authRefresh = task
        defer { authRefresh = nil }
        try await task.value
    }

    private func refreshOrLogin(accountId: String) async throws {
        guard let session = account(id: accountId), session.kind == .kavita else {
            throw KavitaError.unauthorized("Sign in to Kavita.")
        }
        let address = try ServerAddress(userInput: session.serverURL)
        if let pair = try? await KavitaClient.refresh(
            address: address,
            token: session.token,
            refreshToken: session.refreshToken,
            session: urlSession
        ), let token = pair.token, let refresh = pair.refreshToken, !token.isEmpty, !refresh.isEmpty {
            var updated = session
            updated.token = token
            updated.refreshToken = refresh
            try KeychainStore.save(updated)
            reloadAccountsFromKeychain()
            rebuildClients()
            return
        }
        let account = try await KavitaClient.login(
            address: address,
            username: session.username,
            password: session.password,
            session: urlSession
        )
        try await adoptKavita(
            account: account,
            address: address,
            username: session.username,
            password: session.password,
            deviceId: session.deviceId,
            existingId: session.id
        )
    }

    private func adoptKavita(
        account: UserAccount,
        address: ServerAddress,
        username: String,
        password: String,
        deviceId: String,
        existingId: String? = nil
    ) async throws {
        guard let token = account.token, !token.isEmpty,
              let refresh = account.refreshToken, !refresh.isEmpty else {
            throw KavitaError.unauthorized("Kavita did not return a session token.")
        }
        var apiKey = APIKeySelection.preferred(apiKey: account.apiKey, authKeys: account.authKeys ?? []) ?? ""
        let provisional = KavitaClient(address: address, token: token, apiKey: apiKey, session: urlSession)
        if apiKey.isEmpty {
            let created = try await provisional.createAuthKey(name: "shelf", length: 32)
            apiKey = created.key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await provisional.setAPIKey(apiKey)
        }
        guard !apiKey.isEmpty else {
            throw KavitaError.unauthorized("Kavita did not return an API key.")
        }
        let stored = StoredSession(
            id: existingId ?? UUID().uuidString,
            kind: .kavita,
            serverURL: address.display,
            username: account.username ?? username,
            password: password,
            token: token,
            refreshToken: refresh,
            apiKey: apiKey,
            deviceId: deviceId,
            kavitaVersion: account.kavitaVersion
        )
        try KeychainStore.save(stored)
        applySession(stored)
        reloadAccountsFromKeychain()
    }

    private func adoptAudiobookshelf(
        login: AbsLoginResponse,
        address: ServerAddress,
        username: String,
        password: String,
        deviceId: String,
        existingId: String? = nil
    ) throws {
        guard let token = login.user.token, !token.isEmpty else {
            throw KavitaError.unauthorized("Audiobookshelf did not return a session token.")
        }
        let stored = StoredSession(
            id: existingId ?? UUID().uuidString,
            kind: .audiobookshelf,
            serverURL: address.display,
            username: login.user.username ?? username,
            password: password,
            token: token,
            refreshToken: "",
            apiKey: "",
            deviceId: deviceId,
            kavitaVersion: login.serverSettings?.version
        )
        try KeychainStore.save(stored)
        applySession(stored)
        reloadAccountsFromKeychain()
    }

    private func applySession(_ stored: StoredSession) {
        session = stored
        prefilledServer = stored.serverURL
        prefilledUsername = stored.username
        prefilledSource = stored.kind
        reloadAccountsFromKeychain()
        rebuildClients()
        sourcedLibraries = []
        sourcedOnDeck = []
        sourcedListening = []
        activeReader = nil
        activeAudiobook = nil
        homeError = nil
        readerSyncError = nil
        images.removeAllObjects()
        bookPages.removeAllObjects()
        epubResources.removeAllObjects()
        bookPrefetchTask?.cancel()
        bookPrefetchTask = nil
        imagePrefetchTask?.cancel()
        imagePrefetchTask = nil
    }

    private func rebuildClients() {
        kavitaClients = [:]
        absClients = [:]
        for account in accounts {
            guard let address = try? ServerAddress(userInput: account.serverURL) else { continue }
            switch account.kind {
            case .kavita:
                kavitaClients[account.id] = KavitaClient(
                    address: address,
                    token: account.token,
                    apiKey: account.apiKey,
                    session: urlSession
                )
            case .audiobookshelf:
                absClients[account.id] = AudiobookshelfClient(
                    address: address,
                    token: account.token,
                    session: urlSession
                )
            }
        }
    }

    private func reloadAccountsFromKeychain() {
        accounts = (try? KeychainStore.loadAccounts().accounts) ?? accounts
        if let active = try? KeychainStore.load() {
            session = active
        }
    }

    private func removeActiveAccountPreservingOthers() {
        guard let id = session?.id else {
            clearSessionState()
            return
        }
        try? KeychainStore.deleteAccount(id: id)
        let remaining = (try? KeychainStore.loadAccounts()) ?? KeychainAccounts(accounts: [], activeAccountId: nil)
        accounts = remaining.accounts
        if let next = remaining.active {
            applySession(next)
        } else {
            clearSessionState()
        }
    }

    private func clearSessionState() {
        session = nil
        kavitaClients = [:]
        absClients = [:]
        sourcedLibraries = []
        sourcedOnDeck = []
        sourcedListening = []
        activeReader = nil
        activeAudiobook = nil
        homeError = nil
        readerSyncError = nil
        prefilledServer = ""
        prefilledUsername = ""
        images.removeAllObjects()
        bookPages.removeAllObjects()
        epubResources.removeAllObjects()
        bookPrefetchTask?.cancel()
        bookPrefetchTask = nil
        imagePrefetchTask?.cancel()
        imagePrefetchTask = nil
    }
}

final class TrustDelegate: NSObject, URLSessionDelegate {
    var allowUntrusted = false

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if allowUntrusted,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
