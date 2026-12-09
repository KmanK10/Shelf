import SwiftUI
import ShelfCore

private struct ChapterDestination: Hashable {
    var series: Series
    var chapter: Chapter
}

struct HomeView: View {
    @Environment(ShelfModel.self) private var model
    @State private var chapterDestination: ChapterDestination?
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !model.isOnline {
                        Text(model.isAudiobookshelfSession
                              ? "You’re offline. Audiobookshelf needs a network connection."
                              : "You’re offline. Library updates need Kavita; open Downloads for saved chapters.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }

                    if model.isAudiobookshelfSession {
                        continueListeningSection
                        absLibrariesSection
                    } else {
                        continueReadingSection
                        librariesSection
                    }

                    if let homeError = model.homeError {
                        Text(homeError)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }
                }
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Shelf")
            .overlay {
                if model.isLoadingHome && model.libraries.isEmpty && model.absLibraries.isEmpty {
                    ProgressView()
                }
            }
            .refreshable {
                await model.refreshHome()
            }
            .navigationDestination(item: $chapterDestination) { route in
                ChapterDetailView(series: route.series, chapter: route.chapter)
            }
            .alert("Couldn’t update", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
        }
    }

    @ViewBuilder
    private var continueListeningSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Listening")
                .font(.title3.weight(.semibold))
                .padding(.horizontal)

            if model.continueListening.isEmpty && model.homeError == nil && !model.isLoadingHome {
                Text("Audiobooks you have started will show up here.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(model.continueListening) { item in
                            Button {
                                model.openAudiobook(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    AbsCoverImage(itemId: item.id)
                                        .frame(width: 112, height: 112)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    Text(item.title)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .frame(width: 112, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private var absLibrariesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Libraries")
                .font(.title3.weight(.semibold))
                .padding(.horizontal)

            if model.absLibraries.isEmpty && !model.isLoadingHome {
                Text(model.homeError == nil ? "No book libraries yet." : "Libraries could not be loaded.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.absLibraries) { library in
                        NavigationLink {
                            AudiobookLibraryView(library: library)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "headphones")
                                    .frame(width: 44, height: 44)
                                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                Text(library.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 10)
                        }
                        if library.id != model.absLibraries.last?.id {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private var continueReadingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Reading")
                .font(.title3.weight(.semibold))
                .padding(.horizontal)

            if model.onDeck.isEmpty && model.homeError == nil && !model.isLoadingHome {
                Text("Series you have started will show up here.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(model.onDeck) { series in
                            OnDeckCard(
                                series: series,
                                progressFraction: model.continueProgressFraction(for: series)
                            ) {
                                Task { await model.continueReading(series) }
                            } contextMenu: {
                                Button("Go to Book") {
                                    Task { await openContinueDetail(series) }
                                }
                                Button("Resume") {
                                    Task { await model.continueReading(series) }
                                }
                                Button("Start from Beginning") {
                                    Task { await startFromBeginning(series) }
                                }
                                Button("Mark as Read") {
                                    Task { await markContinuePoint(series, read: true) }
                                }
                                Button("Mark as Unread") {
                                    Task { await markContinuePoint(series, read: false) }
                                }
                                downloadMenuButton(for: series)
                            }
                            .id(series.id)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private var librariesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Libraries")
                .font(.title3.weight(.semibold))
                .padding(.horizontal)

            if model.libraries.isEmpty && !model.isLoadingHome {
                Text(model.homeError == nil ? "No libraries yet." : "Libraries could not be loaded.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.libraries) { library in
                        NavigationLink {
                            SeriesListView(library: library)
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(kind: .library(library.id), symbol: "books.vertical")
                                    .frame(width: 44, height: 64)
                                Text(library.displayName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 10)
                        }
                        if library.id != model.libraries.last?.id {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private func downloadMenuButton(for series: Series) -> some View {
        if let item = model.downloads.first(where: { $0.seriesId == series.id }) {
            if model.isDownloading(chapterId: item.chapterId) {
                Text("Downloading…")
            } else {
                Button("Remove Download", role: .destructive) {
                    Task { await downloadContinuePoint(series) }
                }
            }
        } else {
            Button("Download") {
                Task { await downloadContinuePoint(series) }
            }
        }
    }

    private func openContinueDetail(_ series: Series) async {
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            chapterDestination = ChapterDestination(series: series, chapter: chapter)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func startFromBeginning(_ series: Series) async {
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            model.open(chapter: chapter, series: series, fromStart: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func markContinuePoint(_ series: Series, read: Bool) async {
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            if read {
                try await model.markChapterRead(seriesId: series.id, chapterId: chapter.id)
            } else {
                try await model.markChapterUnread(seriesId: series.id, chapterId: chapter.id)
            }
            await model.refreshHome()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func downloadContinuePoint(_ series: Series) async {
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            if model.isDownloaded(chapterId: chapter.id) {
                try model.removeDownload(chapterId: chapter.id)
            } else {
                _ = try await model.downloadChapter(chapter, series: series)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct OnDeckCard<Menu: View>: View {
    var series: Series
    var progressFraction: Double?
    var onTap: () -> Void
    @ViewBuilder var contextMenu: () -> Menu

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                CoverImage(kind: .series(series.id))
                    .frame(width: 112, height: 168)
                    .overlay(alignment: .bottom) {
                        if let progressFraction {
                            ProgressView(value: progressFraction)
                                .padding(6)
                                .background(.ultraThinMaterial)
                        }
                    }
                Text(series.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(width: 112, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .contextMenu(menuItems: contextMenu)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(series.displayName)
        .accessibilityHint("Continues reading. Press and hold for more options.")
    }
}
