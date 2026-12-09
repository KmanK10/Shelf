import SwiftUI
import ShelfCore

struct HomeView: View {
    @Environment(ShelfModel.self) private var model
    @State private var seriesDestination: Series?
    @State private var workingMessage: String?
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            List {
                if !model.isOnline {
                    Section {
                        Text("You’re offline. Library updates need Kavita; open Downloads for saved chapters.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if !model.onDeck.isEmpty {
                    Section("Continue Reading") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(model.onDeck) { series in
                                    OnDeckCard(series: series)
                                        .onTapGesture {
                                            Task { await model.continueReading(series) }
                                        }
                                        .contextMenu {
                                            Button("Go to Series") {
                                                seriesDestination = series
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
                                            Button("Download") {
                                                Task { await downloadContinuePoint(series) }
                                            }
                                        }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                } else if model.homeError == nil && !model.isLoadingHome {
                    Section("Continue Reading") {
                        Text("Series you have started will show up here.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Libraries") {
                    if model.libraries.isEmpty && !model.isLoadingHome {
                        Text(model.homeError == nil ? "No libraries yet." : "Libraries could not be loaded.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.libraries) { library in
                        NavigationLink {
                            SeriesListView(library: library)
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(kind: .library(library.id), symbol: "books.vertical")
                                    .frame(width: 44, height: 64)
                                Text(library.displayName)
                                    .font(.body.weight(.semibold))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                if let homeError = model.homeError {
                    Section {
                        Text(homeError)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Shelf")
            .overlay {
                if model.isLoadingHome && model.libraries.isEmpty {
                    ProgressView()
                }
                if workingMessage != nil {
                    ProgressView(workingMessage ?? "")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .refreshable {
                await model.refreshHome()
            }
            .navigationDestination(item: $seriesDestination) { series in
                SeriesDetailView(series: series)
            }
            .alert("Couldn’t update", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .onChange(of: model.downloadMessage) { _, message in
                if message != nil {
                    workingMessage = nil
                }
            }
        }
    }

    private func startFromBeginning(_ series: Series) async {
        workingMessage = "Opening"
        defer { workingMessage = nil }
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            model.open(chapter: chapter, series: series, fromStart: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func markContinuePoint(_ series: Series, read: Bool) async {
        workingMessage = "Updating"
        defer { workingMessage = nil }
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
        workingMessage = "Downloading"
        defer { workingMessage = nil }
        do {
            let chapter = try await model.chapterForContinue(seriesId: series.id)
            try await model.downloadChapter(chapter, series: series)
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct OnDeckCard: View {
    var series: Series

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(kind: .series(series.id))
                .frame(width: 112, height: 168)
                .overlay(alignment: .bottom) {
                    if let fraction = series.progressFraction {
                        ProgressView(value: fraction)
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(series.displayName)
        .accessibilityHint("Continues reading. Press and hold for more options.")
    }
}
