import SwiftUI
import ShelfCore

struct SeriesDetailView: View {
    var accountId: String
    var series: Series

    @Environment(ShelfModel.self) private var model
    @State private var volumes: [Volume] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isWorking = false

    /// Flat chapter list for comics and books alike (volume name as subtitle when useful).
    private var chapters: [(volume: Volume, chapter: Chapter)] {
        volumes.flatMap { volume in
            (volume.chapters ?? []).map { (volume, $0) }
        }
    }

    private var showsVolumeSubtitle: Bool {
        volumes.filter { !($0.chapters ?? []).isEmpty }.count > 1
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            ForEach(chapters, id: \.chapter.id) { item in
                HStack(spacing: 12) {
                    NavigationLink {
                        ChapterDetailView(accountId: accountId, series: series, chapter: item.chapter)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(
                                accountId: accountId,
                                kind: .chapter(item.chapter.id),
                                volumeId: item.chapter.volumeId,
                                fallbackSeriesId: series.id
                            )
                            .frame(width: 64, height: 96)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.chapter.displayTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if showsVolumeSubtitle {
                                    Text(item.volume.displayTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Text(statusText(item.chapter))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    ChapterMenu(
                        chapter: item.chapter,
                        isDownloaded: model.isDownloaded(chapterId: item.chapter.id),
                        isDownloading: model.isDownloading(chapterId: item.chapter.id),
                        downloadProgress: model.downloadProgress(chapterId: item.chapter.id)
                    ) { fromStart in
                        model.open(chapter: item.chapter, series: series, accountId: accountId, fromStart: fromStart)
                    } onMarkRead: {
                        Task { await mark(item.chapter, read: true) }
                    } onMarkUnread: {
                        Task { await mark(item.chapter, read: false) }
                    } onDownload: {
                        model.toggleChapterDownload(item.chapter, series: series, accountId: accountId)
                    } onRemoveDownload: {
                        Task { await removeDownload(item.chapter) }
                    } onCancelDownload: {
                        model.cancelChapterDownload(chapterId: item.chapter.id)
                    }
                }
            }

            if let source = model.sourceAttribution(accountId: accountId) {
                Section {
                    LabeledContent("Server", value: source.server)
                    LabeledContent("Username", value: source.username)
                }
            }
        }
        .navigationTitle(series.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if (isLoading && volumes.isEmpty) || isWorking {
                ProgressView(isWorking ? "Working" : "")
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func statusText(_ chapter: Chapter) -> String {
        var parts: [String] = []
        if model.isDownloaded(chapterId: chapter.id) {
            parts.append("Downloaded")
        }
        if chapter.isFinished {
            parts.append("Read")
        } else if chapter.canResume {
            if chapter.pageCount > 0 {
                parts.append("In progress · \(chapter.pagesReadCount)/\(chapter.pageCount)")
            } else {
                parts.append("In progress")
            }
        } else if chapter.pageCount > 0 {
            parts.append("\(chapter.pageCount) pages")
        } else {
            parts.append("Unread")
        }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            volumes = try await model.volumes(accountId: accountId, seriesId: series.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func mark(_ chapter: Chapter, read: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            if read {
                try await model.markChapterRead(accountId: accountId, seriesId: series.id, chapterId: chapter.id)
            } else {
                try await model.markChapterUnread(accountId: accountId, seriesId: series.id, chapterId: chapter.id)
            }
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeDownload(_ chapter: Chapter) async {
        do {
            try model.removeDownload(chapterId: chapter.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ChapterMenu: View {
    var chapter: Chapter
    var isDownloaded: Bool
    var isDownloading: Bool
    var downloadProgress: Double? = nil
    var onRead: (Bool) -> Void
    var onMarkRead: () -> Void
    var onMarkUnread: () -> Void
    var onDownload: () -> Void
    var onRemoveDownload: () -> Void
    var onCancelDownload: (() -> Void)? = nil

    var body: some View {
        Menu {
            if chapter.canResume {
                Button("Resume") { onRead(false) }
            }
            Button("Start from Beginning") { onRead(true) }
            if !chapter.isFinished {
                Button("Mark as Read", action: onMarkRead)
            }
            if chapter.pagesReadCount > 0 {
                Button("Mark as Unread", action: onMarkUnread)
            }
            if isDownloading {
                Button("Cancel Download", role: .destructive) {
                    if let onCancelDownload {
                        onCancelDownload()
                    } else {
                        onDownload()
                    }
                }
            } else if isDownloaded {
                Button("Remove Download", role: .destructive, action: onRemoveDownload)
            } else {
                Button("Download", action: onDownload)
            }
        } label: {
            if isDownloading {
                ProgressView(value: downloadProgress ?? 0)
                    .progressViewStyle(.circular)
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Actions")
    }
}
