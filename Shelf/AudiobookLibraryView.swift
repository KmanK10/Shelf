import SwiftUI
import UIKit
import ShelfCore

struct AudiobookLibraryView: View {
    var accountId: String
    var library: AbsLibrary

    @Environment(ShelfModel.self) private var model
    @State private var items: [AbsLibraryItem] = []
    @State private var page = 0
    @State private var total = 0
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var detailItem: AbsLibraryItem?

    var body: some View {
        List {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    Button {
                        detailItem = item
                    } label: {
                        HStack(spacing: 12) {
                            AbsCoverImage(accountId: accountId, itemId: item.id)
                                .frame(width: 44, height: 66)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                if !item.author.isEmpty {
                                    Text(item.author)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Text(statusText(item))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    AudiobookMenu(
                        item: item,
                        isDownloaded: model.isAbsDownloaded(itemId: item.id),
                        isDownloading: model.isAbsDownloading(itemId: item.id),
                        downloadProgress: model.downloadProgress(absItemId: item.id)
                    ) { fromStart in
                        model.openAudiobook(item, accountId: accountId, fromStart: fromStart)
                    } onMarkFinished: {
                        Task { await mark(item, finished: true) }
                    } onMarkUnfinished: {
                        Task { await mark(item, finished: false) }
                    } onDownload: {
                        model.toggleAbsDownload(item, accountId: accountId)
                    } onRemoveDownload: {
                        Task { await removeDownload(item) }
                    } onCancelDownload: {
                        model.cancelAbsDownload(itemId: item.id)
                    }
                }
            }

            if items.count < total {
                Button("Load More") {
                    Task { await loadMore() }
                }
                .disabled(isLoading)
            }
        }
        .navigationTitle(library.name)
        .navigationDestination(item: $detailItem) { item in
            AudiobookDetailView(accountId: accountId, item: item)
        }
        .overlay {
            if (isLoading && items.isEmpty) || isWorking {
                ProgressView(isWorking ? "Working" : "")
            }
        }
        .alert("Couldn’t load audiobooks", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            await reload()
        }
    }

    private func statusText(_ item: AbsLibraryItem) -> String {
        var parts: [String] = []
        if model.isAbsDownloaded(itemId: item.id) {
            parts.append("Downloaded")
        }
        if item.isFinished {
            parts.append("Finished")
        } else if item.canResume, let fraction = item.progressFraction {
            parts.append("In progress · \(Int((fraction * 100).rounded()))%")
        } else if item.durationSeconds > 0 {
            parts.append(item.durationSeconds.clockLabel)
        } else {
            parts.append("Not started")
        }
        return parts.joined(separator: " · ")
    }

    private func reload() async {
        page = 0
        items = []
        await loadMore()
    }

    private func loadMore() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await model.absItems(accountId: accountId, libraryId: library.id, page: page)
            items.append(contentsOf: response.results)
            total = response.total ?? items.count
            page += 1
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func mark(_ item: AbsLibraryItem, finished: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.markAbsFinished(accountId: accountId, itemId: item.id, finished: finished)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeDownload(_ item: AbsLibraryItem) async {
        do {
            try model.removeAbsDownload(itemId: item.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct AbsCoverImage: View {
    var accountId: String
    var itemId: String
    @Environment(ShelfModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.secondarySystemFill)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "headphones")
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: "\(accountId):\(itemId)") {
            await load()
        }
    }

    private func load() async {
        image = await model.absCoverImage(accountId: accountId, itemId: itemId)
    }
}
