import SwiftUI
import ShelfCore

private struct ChapterDestination: Hashable {
    var accountId: String
    var series: Series
    var chapter: Chapter
}

struct DownloadsView: View {
    @Environment(ShelfModel.self) private var model
    @State private var errorMessage: String?
    @State private var chapterDestination: ChapterDestination?

    var body: some View {
        NavigationStack {
            Group {
                if model.downloads.isEmpty {
                    VStack(spacing: 0) {
                        if !model.isOnline {
                            offlineBanner
                        }
                        ContentUnavailableView(
                            "No downloads",
                            systemImage: "arrow.down.circle",
                            description: Text("Download a chapter from its detail page or menu. Shelf keeps it here for offline reading.")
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
                        ForEach(model.downloads) { item in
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
                        .onDelete { indexSet in
                            for index in indexSet {
                                let item = model.downloads[index]
                                try? model.removeDownload(item)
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
