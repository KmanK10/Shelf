import SwiftUI
import ShelfCore

private struct ChapterDestination: Hashable {
    var accountId: String
    var series: Series
    var chapter: Chapter
}

private struct AbsDestination: Hashable {
    var accountId: String
    var item: AbsLibraryItem
}

struct DownloadsView: View {
    @Environment(ShelfModel.self) private var model
    @State private var errorMessage: String?
    @State private var chapterDestination: ChapterDestination?
    @State private var absDestination: AbsDestination?

    private var isEmpty: Bool {
        model.downloads.isEmpty && model.absDownloads.isEmpty && model.activeDownloads.isEmpty
    }

    private var activeReading: [ActiveDownload] {
        model.activeDownloads.filter {
            if case .chapter = $0.kind { return true }
            return false
        }
    }

    private var activeListening: [ActiveDownload] {
        model.activeDownloads.filter {
            if case .abs = $0.kind { return true }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isEmpty {
                    VStack(spacing: 0) {
                        if !model.isOnline {
                            offlineBanner
                        }
                        ContentUnavailableView(
                            "No downloads",
                            systemImage: "arrow.down.circle",
                            description: Text("Download a chapter or audiobook from its detail page or menu. Shelf keeps it here for offline use.")
                        )
                    }
                } else {
                    List {
                        if !model.isOnline {
                            Section {
                                Text("You’re offline. Showing downloads only.")
                                    .font(.footnote)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .listRowBackground(Color.yellow.opacity(0.35))
                            }
                        }
                        if !activeReading.isEmpty || !model.downloads.isEmpty {
                            Section("Reading") {
                                ForEach(activeReading) { item in
                                    activeRow(item)
                                }
                                ForEach(model.downloads) { item in
                                    readingRow(item)
                                }
                                .onDelete { indexSet in
                                    for index in indexSet {
                                        try? model.removeDownload(model.downloads[index])
                                    }
                                }
                            }
                        }
                        if !activeListening.isEmpty || !model.absDownloads.isEmpty {
                            Section("Listening") {
                                ForEach(activeListening) { item in
                                    activeRow(item)
                                }
                                ForEach(model.absDownloads) { item in
                                    listeningRow(item)
                                }
                                .onDelete { indexSet in
                                    for index in indexSet {
                                        try? model.removeAbsDownload(model.absDownloads[index])
                                    }
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle("Downloads")
            .alert("Download error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .navigationDestination(item: $chapterDestination) { route in
                ChapterDetailView(accountId: route.accountId, series: route.series, chapter: route.chapter)
            }
            .navigationDestination(item: $absDestination) { route in
                AudiobookDetailView(accountId: route.accountId, item: route.item)
            }
        }
    }

    private func activeRow(_ item: ActiveDownload) -> some View {
        Button {
            model.cancelActiveDownload(item)
        } label: {
            HStack(spacing: 12) {
                activeCover(item)
                    .opacity(0.55)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(item.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                    HStack(spacing: 10) {
                        ProgressView(value: model.downloadProgressById[item.id] ?? item.progress)
                            .progressViewStyle(.circular)
                        Text("Downloading · \(Int(((model.downloadProgressById[item.id] ?? item.progress) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("Tap to cancel")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .opacity(0.85)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), downloading \(Int(((model.downloadProgressById[item.id] ?? item.progress) * 100).rounded())) percent")
        .accessibilityHint("Cancels the download")
    }

    @ViewBuilder
    private func activeCover(_ item: ActiveDownload) -> some View {
        switch item.kind {
        case .chapter(let chapterId, let seriesId, let volumeId):
            CoverImage(
                accountId: item.accountId,
                kind: .chapter(chapterId),
                volumeId: volumeId,
                fallbackSeriesId: seriesId
            )
            .frame(width: 44, height: 66)
        case .abs(let itemId):
            AbsCoverImage(accountId: item.accountId, itemId: itemId)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func readingRow(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            CoverImage(
                accountId: item.accountId,
                kind: .chapter(item.chapterId),
                volumeId: item.volumeId,
                fallbackSeriesId: item.seriesId
            )
            .frame(width: 44, height: 66)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                Text(item.seriesTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.fileSize), countStyle: .file))
                    if let label = item.accountLabel, !label.isEmpty {
                        Text("·")
                        Text(label)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Read") {
                model.openDownload(item)
            }
            .buttonStyle(.bordered)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Read") { model.openDownload(item) }
            Button("Go to Book") {
                chapterDestination = ChapterDestination(
                    accountId: item.accountId ?? model.session?.id ?? "",
                    series: item.asSeries(),
                    chapter: item.asChapter()
                )
            }
            Button("Remove Download", role: .destructive) {
                do {
                    try model.removeDownload(item)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func listeningRow(_ item: AbsDownloadItem) -> some View {
        HStack(spacing: 12) {
            AbsCoverImage(accountId: item.accountId, itemId: item.itemId)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                Text(item.author.isEmpty ? "Audiobook" : item.author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.fileSize), countStyle: .file))
                    if !item.accountLabel.isEmpty {
                        Text("·")
                        Text(item.accountLabel)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Listen") {
                model.openAbsDownload(item)
            }
            .buttonStyle(.bordered)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Listen") { model.openAbsDownload(item) }
            Button("Go to Book") {
                absDestination = AbsDestination(
                    accountId: item.accountId,
                    item: AbsLibraryItem(
                        id: item.itemId,
                        libraryId: item.libraryId,
                        mediaType: "book",
                        media: AbsMedia(
                            metadata: AbsMediaMetadata(
                                title: item.title,
                                authorName: item.author
                            ),
                            duration: item.durationSeconds
                        ),
                        userMediaProgress: AbsMediaProgress(
                            libraryItemId: item.itemId,
                            duration: item.durationSeconds,
                            currentTime: item.currentTimeSeconds
                        )
                    )
                )
            }
            Button("Remove Download", role: .destructive) {
                do {
                    try model.removeAbsDownload(item)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private var offlineBanner: some View {
        Text("You’re offline. Showing downloads only.")
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.yellow.opacity(0.35))
    }
}
