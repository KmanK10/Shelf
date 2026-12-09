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

struct HomeView: View {
    @Environment(ShelfModel.self) private var model
    @State private var chapterDestination: ChapterDestination?
    @State private var absDestination: AbsDestination?
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !model.isOnline {
                        Text("You’re offline. Open Downloads for saved chapters; live library updates need the network.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }

                    if !model.sourcedOnDeck.isEmpty || model.hasKavitaAccounts {
                        continueReadingSection
                    }
                    if !model.sourcedListening.isEmpty || model.hasAudiobookshelfAccounts {
                        continueListeningSection
                    }
                    librariesSection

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
                if model.isLoadingHome && model.sourcedLibraries.isEmpty {
                    ProgressView()
                }
            }
            .refreshable {
                await model.refreshHome()
            }
            .navigationDestination(item: $chapterDestination) { route in
                ChapterDetailView(accountId: route.accountId, series: route.series, chapter: route.chapter)
            }
            .navigationDestination(item: $absDestination) { route in
                AudiobookDetailView(accountId: route.accountId, item: route.item)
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

            if model.sourcedListening.isEmpty && model.homeError == nil && !model.isLoadingHome {
                Text("Audiobooks you have started will show up here.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(model.sourcedListening) { entry in
                            ListeningCard(
                                accountId: entry.accountId,
                                item: entry.item,
                                accountLabel: entry.accountLabel,
                                progressFraction: model.continueListeningProgressFraction(for: entry)
                            ) {
                                model.openAudiobook(entry.item, accountId: entry.accountId, fromStart: false)
                            } contextMenu: {
                                Button("Go to Book") {
                                    absDestination = AbsDestination(accountId: entry.accountId, item: entry.item)
                                }
                                if entry.item.canResume {
                                    Button("Resume") {
                                        model.openAudiobook(entry.item, accountId: entry.accountId, fromStart: false)
                                    }
                                }
                                Button("Start from Beginning") {
                                    model.openAudiobook(entry.item, accountId: entry.accountId, fromStart: true)
                                }
                                Button("Mark as Finished") {
                                    Task { await markListening(entry, finished: true) }
                                }
                                Button("Mark as Unfinished") {
                                    Task { await markListening(entry, finished: false) }
                                }
                                absDownloadMenuButton(for: entry)
                            }
                            .id(entry.id)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private var continueReadingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Reading")
                .font(.title3.weight(.semibold))
                .padding(.horizontal)

            if model.sourcedOnDeck.isEmpty && model.homeError == nil && !model.isLoadingHome {
                Text("Series you have started will show up here.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(model.sourcedOnDeck) { entry in
                            OnDeckCard(
                                series: entry.series,
                                accountLabel: entry.accountLabel,
                                accountId: entry.accountId,
                                progressFraction: model.continueProgressFraction(for: entry)
                            ) {
                                Task { await model.continueReading(entry) }
                            } contextMenu: {
                                Button("Go to Book") {
                                    Task { await openContinueDetail(entry) }
                                }
                                Button("Resume") {
                                    Task { await model.continueReading(entry) }
                                }
                                Button("Start from Beginning") {
                                    Task { await startFromBeginning(entry) }
                                }
                                Button("Mark as Read") {
                                    Task { await markContinuePoint(entry, read: true) }
                                }
                                Button("Mark as Unread") {
                                    Task { await markContinuePoint(entry, read: false) }
                                }
                                downloadMenuButton(for: entry)
                            }
                            .id(entry.id)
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

            if model.sourcedLibraries.isEmpty && !model.isLoadingHome {
                Text(model.homeError == nil ? "No libraries yet." : "Libraries could not be loaded.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.sourcedLibraries) { library in
                        NavigationLink {
                            if library.kind == .kavita, let kavita = library.kavita {
                                SeriesListView(accountId: library.accountId, library: kavita)
                            } else if let abs = library.abs {
                                AudiobookLibraryView(accountId: library.accountId, library: abs)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                if library.kind == .kavita, let kavita = library.kavita {
                                    CoverImage(accountId: library.accountId, kind: .library(kavita.id), symbol: "books.vertical")
                                        .frame(width: 44, height: 64)
                                } else {
                                    Image(systemName: "headphones")
                                        .frame(width: 44, height: 44)
                                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(library.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(library.accountLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 10)
                        }
                        if library.id != model.sourcedLibraries.last?.id {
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
    private func absDownloadMenuButton(for entry: SourcedListeningItem) -> some View {
        if model.isAbsDownloading(itemId: entry.item.id) {
            Button("Cancel Download", role: .destructive) {
                model.cancelAbsDownload(itemId: entry.item.id)
            }
        } else if model.isAbsDownloaded(itemId: entry.item.id) {
            Button("Remove Download", role: .destructive) {
                do {
                    try model.removeAbsDownload(itemId: entry.item.id)
                } catch {
                    actionError = error.localizedDescription
                }
            }
        } else {
            Button("Download") {
                model.toggleAbsDownload(entry.item, accountId: entry.accountId)
            }
        }
    }

    private func markListening(_ entry: SourcedListeningItem, finished: Bool) async {
        do {
            try await model.markAbsFinished(accountId: entry.accountId, itemId: entry.item.id, finished: finished)
        } catch {
            actionError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func downloadMenuButton(for entry: SourcedSeries) -> some View {
        if let active = model.activeDownloads.first(where: {
            guard case .chapter(_, let seriesId, _) = $0.kind else { return false }
            return seriesId == entry.series.id && $0.accountId == entry.accountId
        }), case .chapter(let chapterId, _, _) = active.kind {
            Button("Cancel Download", role: .destructive) {
                model.cancelChapterDownload(chapterId: chapterId)
            }
        } else if model.downloads.contains(where: {
            $0.seriesId == entry.series.id && ($0.accountId == nil || $0.accountId == entry.accountId)
        }) {
            Button("Remove Download", role: .destructive) {
                Task { await downloadContinuePoint(entry) }
            }
        } else {
            Button("Download") {
                Task { await downloadContinuePoint(entry) }
            }
        }
    }

    private func openContinueDetail(_ entry: SourcedSeries) async {
        do {
            let chapter = try await model.chapterForContinue(accountId: entry.accountId, seriesId: entry.series.id)
            chapterDestination = ChapterDestination(accountId: entry.accountId, series: entry.series, chapter: chapter)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func startFromBeginning(_ entry: SourcedSeries) async {
        do {
            let chapter = try await model.chapterForContinue(accountId: entry.accountId, seriesId: entry.series.id)
            model.open(chapter: chapter, series: entry.series, accountId: entry.accountId, fromStart: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func markContinuePoint(_ entry: SourcedSeries, read: Bool) async {
        do {
            let chapter = try await model.chapterForContinue(accountId: entry.accountId, seriesId: entry.series.id)
            if read {
                try await model.markChapterRead(accountId: entry.accountId, seriesId: entry.series.id, chapterId: chapter.id)
            } else {
                try await model.markChapterUnread(accountId: entry.accountId, seriesId: entry.series.id, chapterId: chapter.id)
            }
            await model.refreshHome()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func downloadContinuePoint(_ entry: SourcedSeries) async {
        do {
            let chapter = try await model.chapterForContinue(accountId: entry.accountId, seriesId: entry.series.id)
            if model.isDownloading(chapterId: chapter.id) {
                model.cancelChapterDownload(chapterId: chapter.id)
            } else if model.isDownloaded(chapterId: chapter.id) {
                try model.removeDownload(chapterId: chapter.id)
            } else {
                model.toggleChapterDownload(chapter, series: entry.series, accountId: entry.accountId)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct OnDeckCard<Menu: View>: View {
    var series: Series
    var accountLabel: String
    var accountId: String
    var progressFraction: Double?
    var onTap: () -> Void
    @ViewBuilder var contextMenu: () -> Menu

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                CoverImage(accountId: accountId, kind: .series(series.id))
                    .frame(width: 112, height: 168)
                    .overlay(alignment: .bottom) {
                        if let progressFraction {
                            CoverProgressBar(fraction: progressFraction)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(series.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(width: 112, alignment: .leading)
                Text(accountLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

private struct ListeningCard<Menu: View>: View {
    var accountId: String
    var item: AbsLibraryItem
    var accountLabel: String
    var progressFraction: Double?
    var onTap: () -> Void
    @ViewBuilder var contextMenu: () -> Menu

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                AbsCoverImage(accountId: accountId, itemId: item.id)
                    .frame(width: 112, height: 112)
                    .overlay(alignment: .bottom) {
                        if let progressFraction {
                            CoverProgressBar(fraction: progressFraction)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(item.title)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(width: 112, alignment: .leading)
                Text(accountLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 112, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu(menuItems: contextMenu)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityHint("Continues listening. Press and hold for more options.")
    }
}
