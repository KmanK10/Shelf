import SwiftUI
import ShelfCore

private struct SeriesSearchDestination: Hashable, Identifiable {
    var id: String { "\(accountId):\(series.id)" }
    var accountId: String
    var series: Series
}

private struct ChapterSearchDestination: Hashable, Identifiable {
    var id: String { "\(accountId):\(chapter.id)" }
    var accountId: String
    var series: Series
    var chapter: Chapter
}

private struct AbsSearchDestination: Hashable, Identifiable {
    var id: String { "\(accountId):\(item.id)" }
    var accountId: String
    var item: AbsLibraryItem
}

struct SearchView: View {
    @Environment(ShelfModel.self) private var model
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var hits: [LibrarySearchResult] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var seriesDestination: SeriesSearchDestination?
    @State private var chapterDestination: ChapterSearchDestination?
    @State private var absDestination: AbsSearchDestination?
    @State private var openingError: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if trimmedQuery.isEmpty {
                    recentList
                } else if let errorMessage, hits.isEmpty {
                    ContentUnavailableView("Search failed", systemImage: "magnifyingglass", description: Text(errorMessage))
                } else if hits.isEmpty && !isSearching {
                    ContentUnavailableView.search(text: query)
                } else {
                    resultsList
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, isPresented: $isSearchPresented, prompt: "Titles across your sources")
            .safeAreaInset(edge: .top, spacing: 0) {
                if !model.isOnline {
                    Text("You’re offline. Search needs the network; open Downloads for saved titles.")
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
            .onChange(of: model.searchFocusNonce) { _, _ in
                isSearchPresented = true
            }
            .navigationDestination(item: $seriesDestination) { route in
                SeriesDetailView(accountId: route.accountId, series: route.series)
            }
            .navigationDestination(item: $chapterDestination) { route in
                ChapterDetailView(accountId: route.accountId, series: route.series, chapter: route.chapter)
            }
            .navigationDestination(item: $absDestination) { route in
                AudiobookDetailView(accountId: route.accountId, item: route.item)
            }
            .alert("Couldn’t open", isPresented: Binding(
                get: { openingError != nil },
                set: { if !$0 { openingError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(openingError ?? "")
            }
        }
    }

    @ViewBuilder
    private var recentList: some View {
        if model.recentSearches.isEmpty {
            ContentUnavailableView(
                "Search",
                systemImage: "magnifyingglass",
                description: Text("Find titles across every signed-in Kavita and Audiobookshelf source. Books you open from search show up here.")
            )
        } else {
            List {
                Section {
                    ForEach(model.recentSearches) { entry in
                        Button {
                            Task { await openRecent(entry) }
                        } label: {
                            searchRow(
                                title: entry.title,
                                subtitle: entry.subtitle,
                                badges: entry.badges,
                                cover: { recentCover(entry) }
                            )
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Remove", role: .destructive) {
                                model.removeRecentSearch(id: entry.id)
                            }
                        }
                    }
                } header: {
                    Text("Recent")
                } footer: {
                    Button("Clear Recents", role: .destructive) {
                        model.clearRecentSearches()
                    }
                    .font(.footnote)
                }
            }
        }
    }

    private var resultsList: some View {
        List(hits) { hit in
            Button {
                Task { await openResult(hit) }
            } label: {
                searchRow(
                    title: hit.title,
                    subtitle: hit.subtitle,
                    badges: hit.badges,
                    cover: { resultCover(hit) }
                )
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

    private func searchRow<Cover: View>(
        title: String,
        subtitle: String,
        badges: [String],
        @ViewBuilder cover: () -> Cover
    ) -> some View {
        HStack(spacing: 12) {
            cover()
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if !badges.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(badges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func recentCover(_ entry: RecentSearchEntry) -> some View {
        switch entry.kind {
        case .kavitaSeries:
            if let seriesId = Int(entry.entityId) {
                CoverImage(accountId: entry.accountId, kind: .series(seriesId))
                    .frame(width: 44, height: 66)
            } else {
                placeholderCover(systemImage: "book.closed")
            }
        case .kavitaChapter:
            if let chapterId = Int(entry.entityId) {
                CoverImage(accountId: entry.accountId, kind: .chapter(chapterId))
                    .frame(width: 44, height: 66)
            } else {
                placeholderCover(systemImage: "book.closed")
            }
        case .absItem:
            AbsCoverImage(accountId: entry.accountId, itemId: entry.entityId)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder
    private func resultCover(_ hit: LibrarySearchResult) -> some View {
        switch hit.kind {
        case .kavitaSeries(let seriesHit):
            CoverImage(accountId: hit.accountId, kind: .series(seriesHit.seriesId))
                .frame(width: 44, height: 66)
        case .kavitaChapter(let chapter):
            CoverImage(accountId: hit.accountId, kind: .chapter(chapter.id), volumeId: chapter.volumeId)
                .frame(width: 44, height: 66)
        case .abs(let item):
            AbsCoverImage(accountId: hit.accountId, itemId: item.id)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func placeholderCover(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .frame(width: 44, height: 66)
            .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(.secondary)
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
            errorMessage = "You’re offline. Open Downloads for saved titles."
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

    private func openResult(_ hit: LibrarySearchResult) async {
        model.recordSearchOpen(hit.recentEntry)
        switch hit.kind {
        case .kavitaSeries(let seriesHit):
            do {
                let series = try await model.seriesForSearchHit(accountId: hit.accountId, hit: seriesHit)
                seriesDestination = SeriesSearchDestination(accountId: hit.accountId, series: series)
            } catch {
                openingError = error.localizedDescription
            }
        case .kavitaChapter(let chapter):
            do {
                let (series, fresh) = try await model.seriesAndChapterForSearchChapter(
                    accountId: hit.accountId,
                    chapter: chapter
                )
                chapterDestination = ChapterSearchDestination(
                    accountId: hit.accountId,
                    series: series,
                    chapter: fresh
                )
            } catch {
                openingError = error.localizedDescription
            }
        case .abs(let item):
            absDestination = AbsSearchDestination(accountId: hit.accountId, item: item)
        }
    }

    private func openRecent(_ entry: RecentSearchEntry) async {
        model.recordSearchOpen(entry)
        switch entry.kind {
        case .kavitaSeries:
            do {
                let series = try await model.seriesForRecent(entry)
                seriesDestination = SeriesSearchDestination(accountId: entry.accountId, series: series)
            } catch {
                openingError = error.localizedDescription
            }
        case .kavitaChapter:
            do {
                let (series, chapter) = try await model.seriesAndChapterForRecent(entry)
                chapterDestination = ChapterSearchDestination(
                    accountId: entry.accountId,
                    series: series,
                    chapter: chapter
                )
            } catch {
                openingError = error.localizedDescription
            }
        case .absItem:
            absDestination = AbsSearchDestination(
                accountId: entry.accountId,
                item: AbsLibraryItem(
                    id: entry.entityId,
                    media: AbsMedia(
                        metadata: AbsMediaMetadata(
                            title: entry.title,
                            authorName: entry.subtitle == entry.accountLabel ? nil : entry.subtitle
                        )
                    )
                )
            )
        }
    }
}
