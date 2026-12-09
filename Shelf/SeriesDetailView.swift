import SwiftUI
import ShelfCore

struct SeriesDetailView: View {
    var series: Series

    @Environment(ShelfModel.self) private var model
    @State private var volumes: [Volume] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isWorking = false

    private var volumeGroups: [Volume] {
        volumes.filter { !($0.chapters ?? []).isEmpty }
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            ForEach(volumeGroups) { volume in
                Section {
                    ForEach(volume.chapters ?? []) { chapter in
                        HStack(spacing: 12) {
                            NavigationLink {
                                ChapterDetailView(series: series, chapter: chapter)
                            } label: {
                                HStack(spacing: 12) {
                                    CoverImage(
                                        kind: .chapter(chapter.id),
                                        volumeId: chapter.volumeId,
                                        fallbackSeriesId: series.id
                                    )
                                    .frame(width: 64, height: 96)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(chapter.displayTitle)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        Text(statusText(chapter))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            ChapterMenu(
                                chapter: chapter,
                                isDownloaded: model.isDownloaded(chapterId: chapter.id),
                                isDownloading: model.isDownloading(chapterId: chapter.id)
                            ) { fromStart in
                                model.open(chapter: chapter, series: series, fromStart: fromStart)
                            } onMarkRead: {
                                Task { await mark(chapter, read: true) }
                            } onMarkUnread: {
                                Task { await mark(chapter, read: false) }
                            } onDownload: {
                                Task { await download(chapter) }
                            } onRemoveDownload: {
                                Task { await removeDownload(chapter) }
                            }
                        }
                    }
                } header: {
                    if volumeGroups.count > 1 {
                        Text(volume.displayTitle)
                    }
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
            volumes = try await model.volumes(seriesId: series.id)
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
                try await model.markChapterRead(seriesId: series.id, chapterId: chapter.id)
            } else {
                try await model.markChapterUnread(seriesId: series.id, chapterId: chapter.id)
            }
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func download(_ chapter: Chapter) async {
        do {
            _ = try await model.downloadChapter(chapter, series: series)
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
    var onRead: (Bool) -> Void
    var onMarkRead: () -> Void
    var onMarkUnread: () -> Void
    var onDownload: () -> Void
    var onRemoveDownload: () -> Void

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
                Text("Downloading…")
            } else if isDownloaded {
                Button("Remove Download", role: .destructive, action: onRemoveDownload)
            } else {
                Button("Download", action: onDownload)
            }
        } label: {
            if isDownloading {
                ProgressView()
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .disabled(isDownloading)
        .accessibilityLabel("Actions")
    }
}
