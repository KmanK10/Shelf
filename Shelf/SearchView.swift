import SwiftUI
import ShelfCore

struct SearchView: View {
    @Environment(ShelfModel.self) private var model
    @State private var query = ""
    @State private var hits: [SourcedSearchHit] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Search", systemImage: "magnifyingglass", description: Text("Find a series across your Kavita sources."))
                } else if let errorMessage, hits.isEmpty {
                    ContentUnavailableView("Search failed", systemImage: "magnifyingglass", description: Text(errorMessage))
                } else if hits.isEmpty && !isSearching {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(hits) { hit in
                        Button {
                            Task {
                                do {
                                    try await model.open(hit: hit)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(accountId: hit.accountId, kind: .series(hit.hit.seriesId))
                                    .frame(width: 44, height: 66)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.hit.displayName)
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        Text(hit.accountLabel)
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                        if let library = hit.hit.libraryName, !library.isEmpty {
                                            Text("·")
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                            Text(library)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .overlay {
                        if isSearching && hits.isEmpty {
                            ProgressView()
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        if let errorMessage, !hits.isEmpty {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .padding()
                                .frame(maxWidth: .infinity)
                                .background(.bar)
                        }
                    }
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Series")
            .safeAreaInset(edge: .top, spacing: 0) {
                if !model.isOnline {
                    Text("You’re offline. Search needs your Kavita sources; open Downloads for saved chapters.")
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.yellow.opacity(0.35))
                }
            }
            .onChange(of: query) { _, newValue in
                searchTask?.cancel()
                searchTask = Task { await search(newValue) }
            }
        }
    }

    private func search(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hits = []
            errorMessage = nil
            return
        }
        guard model.isOnline else {
            hits = []
            errorMessage = "You’re offline. Open Downloads for saved chapters."
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let found = try await model.search(query: trimmed)
            guard !Task.isCancelled else { return }
            hits = found
            errorMessage = nil
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}
