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

    var body: some View {
        List {
            ForEach(items) { item in
                Button {
                    model.openAudiobook(item, accountId: accountId)
                } label: {
                    HStack(spacing: 12) {
                        AbsCoverImage(accountId: accountId, itemId: item.id)
                            .frame(width: 52, height: 52)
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
                        }
                        Spacer()
                        Image(systemName: "play.circle")
                            .foregroundStyle(.tint)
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
        .overlay {
            if isLoading && items.isEmpty {
                ProgressView()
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
