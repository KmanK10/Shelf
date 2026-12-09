import Foundation
import Network
import SwiftUI
import UIKit
import ShelfCore

enum ShelfDefaults {
    static let direction = "readingDirection"
    static let allowUntrusted = "allowUntrustedCertificates"
    static let appearance = "appAppearance"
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
    var title: String
    var author: String
}

@MainActor
@Observable
final class ShelfModel {
    private(set) var accounts: [StoredSession] = []
    private(set) var session: StoredSession?
    var isRestoring = true
    var libraries: [Library] = []
    var onDeck: [Series] = []
    var absLibraries: [AbsLibrary] = []
    var continueListening: [AbsLibraryItem] = []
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
    private(set) var isOnline = true

    var isKavitaSession: Bool { session?.kind != .audiobookshelf }
    var isAudiobookshelfSession: Bool { session?.kind == .audiobookshelf }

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

    @ObservationIgnored private var client: KavitaClient?
    @ObservationIgnored private var absClient: AudiobookshelfClient?
    @ObservationIgnored private var didRestore = false
    @ObservationIgnored private var authRefresh: Task<Void, Error>?
    @ObservationIgnored private let trustDelegate = TrustDelegate()
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private let images = NSCache<NSURL, UIImage>()
    @ObservationIgnored private let bookPages = NSCache<NSString, NSString>()
    @ObservationIgnored private let epubResources = NSCache<NSURL, EpubResourceSchemeHandler.CacheEntry>()
    @ObservationIgnored private var bookPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var imagePrefetchTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private let pathQueue = DispatchQueue(label: "com.kiefermenard.shelf.network")

    init() {
        let storedDirection = UserDefaults.standard.string(forKey: ShelfDefaults.direction) ?? ""
        let storedAppearance = UserDefaults.standard.string(forKey: ShelfDefaults.appearance) ?? ""
        let allowUntrusted = UserDefaults.standard.bool(forKey: ShelfDefaults.allowUntrusted)
        readingDirection = ReadingDirection(rawValue: storedDirection) ?? .leftToRight
        appearance = AppAppearance(rawValue: storedAppearance) ?? .system
        allowUntrustedCertificates = allowUntrusted
        trustDelegate.allowUntrusted = allowUntrusted
        bookPages.countLimit = 48
        epubResources.countLimit = 256
        images.countLimit = 64

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        urlSession = URLSession(configuration: configuration, delegate: trustDelegate, delegateQueue: nil)
        downloads = DownloadStore.loadAll()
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
            bindClients(for: session)
        }
    }

    func restoreIfNeeded() async {
        guard !didRestore else { return }
        didRestore = true
        defer { isRestoring = false }
        guard let session else { return }
        downloads = DownloadStore.loadAll()
        guard isOnline else {
            homeError = "You’re offline. Open Downloads to read saved chapters."
            return
        }
        do {
            if session.kind == .audiobookshelf {
                _ = try await withAbsClient { try await $0.authorize() }
            } else {
                await syncDownloadProgressToServer()
                _ = try await withClient { try await $0.libraries() }
            }
            await refreshHome()
        } catch KavitaError.unauthorized {
            let server = session.serverURL
            let username = session.username
            let kind = session.kind
            removeActiveAccountPreservingOthers()
            prefilledServer = server
            prefilledUsername = username
            prefilledSource = kind
            loginMessage = "Sign in again to continue."
        } catch {
            homeError = offlineAwareMessage(for: error)
        }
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

    func switchAccount(id: String) async {
        guard let next = accounts.first(where: { $0.id == id }) else { return }
        do {
            try KeychainStore.setActiveAccountId(id)
        } catch {
            homeError = error.localizedDescription
            return
        }
        applySession(next)
        await refreshHome()
    }

    func refreshHome() async {
        guard session != nil else { return }
        downloads = DownloadStore.loadAll()
        guard isOnline else {
            homeError = "You’re offline. Open Downloads to read saved chapters."
            isLoadingHome = false
            return
        }
        isLoadingHome = true
        defer { isLoadingHome = false }
        do {
            if isAudiobookshelfSession {
                libraries = []
                onDeck = []
                let libs = try await withAbsClient { try await $0.libraries() }
                absLibraries = libs.filter(\.isBookLibrary)
                continueListening = try await withAbsClient { try await $0.itemsInProgress(limit: 25) }
            } else {
                absLibraries = []
                continueListening = []
                libraries = try await withClient { try await $0.libraries() }
                onDeck = try await withClient { try await $0.onDeck(libraryId: 0, page: 1, pageSize: 20) }.items
            }
            homeError = nil
        } catch {
            homeError = offlineAwareMessage(for: error)
        }
    }

    func refreshTokensQuietly() async {
        guard let session, session.kind == .kavita else { return }
        try? await refreshSession()
    }

    func absItems(libraryId: String, page: Int = 0) async throws -> AbsLibraryItemsPage {
        try await withAbsClient { try await $0.items(in: libraryId, page: page, limit: 50) }
    }

    func openAudiobook(_ item: AbsLibraryItem) {
        activeAudiobook = AudiobookLaunch(id: item.id, title: item.title, author: item.author)
    }

    func absCoverURL(itemId: String) -> URL? {
        guard let session, session.kind == .audiobookshelf,
              let client = absClient else { return nil }
        return client.coverURL(itemId: itemId, token: session.token)
    }

    func absCoverImage(itemId: String) async -> UIImage? {
        guard let url = absCoverURL(itemId: itemId),
              let client = absClient else { return nil }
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

    func startAbsPlayback(itemId: String) async throws -> (AbsPlaybackSession, [URL]) {
        let deviceId = session?.deviceId ?? "shelf"
        let playback = try await withAbsClient { try await $0.startPlayback(itemId: itemId, deviceId: deviceId) }
        let token = session?.token ?? ""
        let urls = (playback.audioTracks ?? []).compactMap { track -> URL? in
            guard let content = track.contentUrl else { return nil }
            return absClient?.absoluteMediaURL(content, token: token)
        }
        guard !urls.isEmpty else {
            throw KavitaError.transport("Audiobookshelf did not return playable audio tracks.")
        }
        return (playback, urls)
    }

    func syncAbsProgress(itemId: String, sessionId: String?, currentTime: Double, duration: Double, listened: Double) async {
        guard isAudiobookshelfSession else { return }
        let finished = duration > 0 && currentTime >= duration - 1
        try? await withAbsClient {
            try await $0.syncProgress(
                itemId: itemId,
                currentTime: currentTime,
                duration: duration,
                isFinished: finished
            )
        }
        if let sessionId {
            try? await withAbsClient {
                try await $0.syncSession(sessionId: sessionId, currentTime: currentTime, timeListening: listened)
            }
        }
    }

    func closeAbsSession(_ sessionId: String) async {
        try? await withAbsClient { try await $0.closeSession(sessionId: sessionId) }
    }

    func seriesPage(libraryId: Int, page: Int, pageSize: Int) async throws -> Page<Series> {
        try await withClient { try await $0.series(in: libraryId, page: page, pageSize: pageSize) }
    }

    func volumes(seriesId: Int) async throws -> [Volume] {
        try await withClient { try await $0.volumes(seriesId: seriesId) }
    }

    func search(query: String) async throws -> [SearchHit] {
        let group = try await withClient { try await $0.search(query: query) }
        return group.series ?? []
    }

    func continueReading(_ series: Series) async {
        do {
            let chapter = try await chapterForContinue(seriesId: series.id)
            open(chapter: chapter, series: series)
        } catch {
            homeError = error.localizedDescription
        }
    }

    func chapterForContinue(seriesId: Int) async throws -> Chapter {
        try await withClient { try await $0.continuePoint(seriesId: seriesId) }
    }

    func open(chapter: Chapter, series: Series, fromStart: Bool = false, forcedPage: Int? = nil) {
        activeReader = makeLaunch(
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

    func chapter(id: Int) async throws -> Chapter {
        try await withClient { try await $0.chapter(id: id) }
    }

    func seriesMetadata(seriesId: Int) async throws -> SeriesMetadata {
        try await withClient { try await $0.seriesMetadata(seriesId: seriesId) }
    }

    func seriesBookmarks(seriesId: Int) async throws -> [PageBookmark] {
        try await withClient { try await $0.bookmarks(seriesId: seriesId) }
    }

    func addBookmark(seriesId: Int, volumeId: Int, chapterId: Int, page: Int) async throws {
        try await withClient { try await $0.addBookmark(seriesId: seriesId, volumeId: volumeId, chapterId: chapterId, page: page) }
    }

    func removeBookmark(_ bookmark: PageBookmark) async throws {
        try await withClient { try await $0.removeBookmark(bookmark) }
    }

    func markChapterRead(seriesId: Int, chapterId: Int) async throws {
        try await withClient { try await $0.markChapterRead(seriesId: seriesId, chapterId: chapterId) }
    }

    func markChapterUnread(seriesId: Int, chapterId: Int) async throws {
        try await withClient { try await $0.markChaptersUnread(seriesId: seriesId, chapterIds: [chapterId]) }
    }

    func isDownloading(chapterId: Int) -> Bool {
        downloadingChapterIds.contains(chapterId)
    }

    @discardableResult
    func downloadChapter(_ chapter: Chapter, series: Series) async throws -> DownloadItem {
        guard !downloadingChapterIds.contains(chapter.id) else {
            if let existing = DownloadStore.item(chapterId: chapter.id) { return existing }
            throw KavitaError.transport("That download is already in progress.")
        }
        downloadingChapterIds.insert(chapter.id)
        defer { downloadingChapterIds.remove(chapter.id) }

        var pageIndex = max(0, chapter.pagesReadCount)
        var scroll: String?
        if isOnline {
            let launch = makeLaunch(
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
        let file = try await withClient { try await $0.downloadChapter(chapterId: chapter.id) }
        let item = try DownloadStore.save(
            chapter: chapter,
            series: series,
            file: file,
            pageIndex: pageIndex,
            bookScrollId: scroll
        )
        downloads = DownloadStore.loadAll()
        return item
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
        guard !pending.isEmpty, isOnline, client != nil else { return }
        var remainingErrors: [String] = []
        for item in pending {
            var pageCount = max(item.pageCount, 1)
            var pageIndex = min(max(0, item.pageIndex), pageCount - 1)
            // Map local EPUB spine progress onto Kavita’s page count when they differ.
            if ReadingKind.kind(for: item.format) == .epub,
               let info = try? await withClient({ try await $0.bookInfo(chapterId: item.chapterId) }),
               let serverPages = info.pages, serverPages > 0 {
                if pageCount > 1, serverPages != pageCount {
                    let ratio = Double(pageIndex) / Double(pageCount - 1)
                    pageIndex = Int((ratio * Double(serverPages - 1)).rounded())
                }
                pageCount = serverPages
                pageIndex = min(max(0, pageIndex), max(pageCount - 1, 0))
            }
            let launch = ReaderLaunch(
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
    func continueProgressFraction(for series: Series) -> Double? {
        if let item = downloads.first(where: { $0.seriesId == series.id }), item.pageCount > 0 {
            let local = min(1, Double(item.pageIndex + 1) / Double(max(item.pageCount, 1)))
            if let server = series.progressFraction {
                // While local edits are pending, trust local; otherwise take the farther position.
                return item.needsSync ? local : max(server, local)
            }
            return local
        }
        return series.progressFraction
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

    func open(hit: SearchHit) async throws {
        let series = try await withClient { try await $0.series(id: hit.seriesId) }
        let chapter = try await withClient { try await $0.continuePoint(seriesId: series.id) }
        open(chapter: chapter, series: series)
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
            let info = try await withClient { try await $0.bookInfo(chapterId: launch.chapterId) }
            if let pages = info.pages, pages > 0 {
                updated.pageCount = pages
            }
            if updated.format == .unknown, let format = info.seriesFormat {
                updated.format = format
            }
            return updated
        }
        let info = try await withClient { try await $0.chapterInfo(chapterId: launch.chapterId) }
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
               let book = try await withClient({ try await $0.koreaderProgress(hash: hash) }),
               let raw = book.progress,
               let decoded = KoreaderProgress.decode(raw) {
                return decoded
            }
            let progress = try await withClient { try await $0.progress(chapterId: launch.chapterId) }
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
            try await withClient { client in
                if let hash = launch.koreaderHash {
                    let encoded = KoreaderProgress.encode(pageIndex: stored, format: launch.format, bookScrollId: scroll)
                    let payload = KoreaderProgress.payload(
                        documentHash: hash,
                        deviceId: self.session?.deviceId ?? "shelf",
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
        let identifier = try await withClient { client in
            forward
                ? try await client.nextChapter(seriesId: launch.seriesId, volumeId: launch.volumeId, chapterId: launch.chapterId)
                : try await client.previousChapter(seriesId: launch.seriesId, volumeId: launch.volumeId, chapterId: launch.chapterId)
        }
        guard identifier > 0, identifier != launch.chapterId else { return nil }
        let chapter = try await withClient { try await $0.chapter(id: identifier) }
        return launch.replacing(chapter: chapter, seriesTitle: launch.seriesTitle)
    }

    func bookPage(chapterId: Int, page: Int) async throws -> String {
        let key = "\(chapterId):\(page)" as NSString
        if let cached = bookPages.object(forKey: key) {
            return cached as String
        }
        let fragment = try await withClient { try await $0.bookPage(chapterId: chapterId, page: page) }
        bookPages.setObject(fragment as NSString, forKey: key)
        return fragment
    }

    /// Warm the next/previous spine pages so online flipping stays download-snappy.
    func prefetchBookPages(chapterId: Int, around page: Int, pageCount: Int, radius: Int = 4) {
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
                let fragment = try? await self.bookPage(chapterId: chapterId, page: target)
                if let fragment {
                    await self.prefetchEpubResources(in: fragment)
                }
            }
            // Also warm resources referenced by the page the reader is on.
            if let current = try? await self.bookPage(chapterId: chapterId, page: page) {
                await self.prefetchEpubResources(in: current)
            }
        }
    }

    func makeEpubResourceHandler() -> EpubResourceSchemeHandler {
        EpubResourceSchemeHandler(
            cache: epubResources,
            transportScheme: epubScheme(),
            loader: { [weak self] url in
                guard let self else { throw KavitaError.unauthorized("Signed out") }
                return try await self.loadEpubResource(url)
            }
        )
    }

    func loadEpubResource(_ url: URL) async throws -> (Data, String?) {
        let data = try await withClient { try await $0.data(from: url) }
        let mime = EpubResourceSchemeHandler.guessMIMEType(for: url)
        return (data, mime)
    }

    private func prefetchEpubResources(in fragment: String) async {
        let html = EpubHTML.document(from: fragment)
        guard let regex = try? NSRegularExpression(
            pattern: #"shelf-epub://([^"'\)\s]+)"#,
            options: [.caseInsensitive]
        ) else {
            return
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: range)
        let transport = epubScheme()
        for match in matches {
            if Task.isCancelled { return }
            guard let urlRange = Range(match.range, in: html) else { continue }
            let shelfString = String(html[urlRange])
            guard let shelfURL = URL(string: shelfString) else { continue }
            if epubResources.object(forKey: shelfURL as NSURL) != nil { continue }
            guard let remote = EpubResourceSchemeHandler.remoteURL(from: shelfURL, transportScheme: transport) else {
                continue
            }
            if let (data, mime) = try? await loadEpubResource(remote) {
                epubResources.setObject(
                    EpubResourceSchemeHandler.CacheEntry(data: data as NSData, mimeType: mime ?? "application/octet-stream"),
                    forKey: shelfURL as NSURL
                )
            }
        }
    }

    func bookChapters(chapterId: Int) async throws -> [BookChapterItem] {
        try await withClient { try await $0.bookChapters(chapterId: chapterId) }
    }

    func pdfData(chapterId: Int, localFileURL: URL? = nil) async throws -> Data {
        if let localFileURL {
            return try Data(contentsOf: localFileURL)
        }
        return try await withClient { client in
            let apiKey = await client.currentAPIKey
            guard let url = client.pdfURL(chapterId: chapterId, apiKey: apiKey) else {
                throw KavitaError.invalidServerURL
            }
            return try await client.data(from: url)
        }
    }

    func pageImage(chapterId: Int, page: Int, localPageURLs: [URL]? = nil) async -> UIImage? {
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
            return try await withClient { client in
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

    /// Warm nearby comic pages in memory so online flips stay download-snappy.
    /// Skipped for on-disk downloads — those are already local.
    func prefetchPageImages(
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
                _ = await self.pageImage(chapterId: chapterId, page: target, localPageURLs: nil)
            }
        }
    }

    func coverImage(seriesId: Int) async -> UIImage? {
        await remoteImage { client, apiKey in
            client.seriesCoverURL(seriesId: seriesId, apiKey: apiKey)
        }
    }

    func libraryImage(libraryId: Int) async -> UIImage? {
        await remoteImage { client, apiKey in
            client.libraryCoverURL(libraryId: libraryId, apiKey: apiKey)
        }
    }

    func chapterImage(chapterId: Int) async -> UIImage? {
        await remoteImage { client, apiKey in
            client.chapterCoverURL(chapterId: chapterId, apiKey: apiKey)
        }
    }

    func volumeImage(volumeId: Int) async -> UIImage? {
        await remoteImage { client, apiKey in
            client.volumeCoverURL(volumeId: volumeId, apiKey: apiKey)
        }
    }

    func epubScheme() -> String {
        guard let server = session?.serverURL, let address = try? ServerAddress(userInput: server) else {
            return "https"
        }
        return address.origin.scheme ?? "https"
    }

    /// `makeURL` stays synchronous. It only calls nonisolated URL builders, after the API key has been copied off the actor.
    private func remoteImage(_ makeURL: (KavitaClient, String) -> URL?) async -> UIImage? {
        do {
            return try await withClient { client in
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

    private func withClient<T>(_ work: (KavitaClient) async throws -> T) async throws -> T {
        guard let client else {
            throw KavitaError.unauthorized("Sign in to Kavita.")
        }
        do {
            return try await work(client)
        } catch KavitaError.unauthorized {
            try await refreshSession()
            return try await work(client)
        }
    }

    private func refreshSession() async throws {
        if let authRefresh {
            try await authRefresh.value
            return
        }
        let task = Task { @MainActor in
            try await self.refreshOrLogin()
        }
        authRefresh = task
        defer { authRefresh = nil }
        try await task.value
    }

    private func refreshOrLogin() async throws {
        guard let session else {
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
            self.session = updated
            await client?.setToken(token)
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
        bindClients(for: stored)
        prefilledServer = stored.serverURL
        prefilledUsername = stored.username
        prefilledSource = stored.kind
        libraries = []
        onDeck = []
        absLibraries = []
        continueListening = []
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

    private func bindClients(for session: StoredSession) {
        client = nil
        absClient = nil
        guard let address = try? ServerAddress(userInput: session.serverURL) else { return }
        switch session.kind {
        case .kavita:
            client = KavitaClient(
                address: address,
                token: session.token,
                apiKey: session.apiKey,
                session: urlSession
            )
        case .audiobookshelf:
            absClient = AudiobookshelfClient(
                address: address,
                token: session.token,
                session: urlSession
            )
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
        client = nil
        absClient = nil
        libraries = []
        onDeck = []
        absLibraries = []
        continueListening = []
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

    private func withAbsClient<T>(_ work: (AudiobookshelfClient) async throws -> T) async throws -> T {
        guard let absClient else {
            throw KavitaError.unauthorized("Sign in to Audiobookshelf.")
        }
        do {
            return try await work(absClient)
        } catch KavitaError.unauthorized {
            // ABS has no refresh-token flow; force a password re-login.
            throw KavitaError.unauthorized("Sign in to Audiobookshelf again.")
        }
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
