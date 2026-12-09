import SwiftUI
import ShelfCore

struct DownloadsView: View {
    @Environment(ShelfModel.self) private var model
    @State private var errorMessage: String?
    @State private var seriesDestination: Series?

    var body: some View {
        NavigationStack {
            Group {
                if model.downloads.isEmpty {
                    ContentUnavailableView(
                        "No downloads",
                        systemImage: "arrow.down.circle",
                        description: Text("Download a chapter from its detail page or menu. Shelf keeps it here for offline reading.")
                    )
                } else {
                    List {
                        ForEach(model.downloads) { item in
                            HStack(spacing: 12) {
                                CoverImage(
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
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.fileSize), countStyle: .file))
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
                                Button("Go to Series") {
                                    seriesDestination = Series(
                                        id: item.seriesId,
                                        name: item.seriesTitle,
                                        format: item.format,
                                        libraryId: item.libraryId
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
                }
            }
            .navigationTitle("Downloads")
            .overlay(alignment: .top) {
                if !model.isOnline {
                    Text("You’re offline. Showing downloads only.")
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.yellow.opacity(0.35))
                }
            }
            .alert("Download error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .navigationDestination(item: $seriesDestination) { series in
                SeriesDetailView(series: series)
            }
        }
    }
}
