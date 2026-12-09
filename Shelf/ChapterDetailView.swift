import SwiftUI
import ShelfCore

struct ChapterDetailView: View {
    var accountId: String
    var series: Series
    var chapter: Chapter

    @Environment(ShelfModel.self) private var model
    @State private var detail: Chapter
    @State private var metadata: SeriesMetadata?
    @State private var errorMessage: String?
    @State private var isWorking = false

    init(accountId: String, series: Series, chapter: Chapter) {
        self.accountId = accountId
        self.series = series
        self.chapter = chapter
        _detail = State(initialValue: chapter)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    CoverImage(
                        accountId: accountId,
                        kind: .chapter(detail.id),
                        volumeId: detail.volumeId,
                        fallbackSeriesId: series.id
                    )
                    .frame(width: 132, height: 198)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.displayTitle)
                            .font(.title2.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let authorLine {
                            Text(authorLine)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text(series.displayName)
                            .font(.subheadline)
                        if let publicationText {
                            Text(publicationText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(progressLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(spacing: 10) {
                    if detail.canResume {
                        Button {
                            model.open(chapter: detail, series: series, accountId: accountId, fromStart: false)
                        } label: {
                            Label("Resume", systemImage: "book")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button {
                            model.open(chapter: detail, series: series, accountId: accountId, fromStart: true)
                        } label: {
                            Label("Start from Beginning", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            model.open(chapter: detail, series: series, accountId: accountId, fromStart: true)
                        } label: {
                            Label("Start from Beginning", systemImage: "book")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }

                    if !detail.isFinished {
                        Button {
                            Task { await mark(read: true) }
                        } label: {
                            Label("Mark as Read", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if detail.pagesReadCount > 0 {
                        Button {
                            Task { await mark(read: false) }
                        } label: {
                            Label("Mark as Unread", systemImage: "circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    downloadButton
                }

                if let summary = preferredSummary {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Summary")
                            .font(.headline)
                        Text(summary)
                            .font(.body)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    metadataRow("Author", authorLine)
                    metadataRow("Publication date", publicationText)
                    metadataRow("Series", series.displayName)
                    metadataRow("Volume", detail.volumeTitle)
                    metadataRow("Genre", joined(detail.genres) ?? joined(metadata?.genres))
                    metadataRow("Publisher", joined(detail.publishers) ?? joined(metadata?.publishers))
                    metadataRow("Tags", joined(detail.tags) ?? joined(metadata?.tags))
                    metadataRow("Language", nonempty(detail.language) ?? nonempty(metadata?.language))
                    metadataRow("ISBN", nonempty(detail.isbn))
                    metadataRow("Age rating", ageRatingText(detail.ageRating ?? metadata?.ageRating))
                    metadataRow("Status", publicationStatusText(detail.publicationStatus ?? metadata?.publicationStatus))
                    if let source = model.sourceAttribution(accountId: accountId) {
                        metadataRow("Server", source.server)
                        metadataRow("Username", source.username)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(detail.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isWorking {
                ProgressView("Working")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task {
            await load()
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        let isDownloading = model.downloadingChapterIds.contains(detail.id)
        let isDownloaded = model.downloads.contains { $0.chapterId == detail.id }
        let downloadFraction = model.downloadProgressById["chapter:\(detail.id)"] ?? 0

        if isDownloaded, !isDownloading {
            Button {
                Task { await removeDownload() }
            } label: {
                Label("Remove Download", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
            .id("chapter-download-remove-\(detail.id)")
        } else {
            Button {
                errorMessage = nil
                model.toggleChapterDownload(detail, series: series, accountId: accountId)
            } label: {
                HStack(spacing: 10) {
                    if isDownloading {
                        ProgressView(value: downloadFraction)
                            .progressViewStyle(.circular)
                        Text("Cancel Download")
                            .font(.body.weight(.semibold))
                        Spacer(minLength: 0)
                        Text("\(Int((downloadFraction * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Download", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
            .id("chapter-download-\(detail.id)-\(isDownloading)-\(isDownloaded)")
            .accessibilityLabel(isDownloading ? "Cancel download" : "Download")
            .accessibilityValue(isDownloading ? "\(Int((downloadFraction * 100).rounded())) percent" : "")
        }
    }

    private var authorLine: String? {
        joined(detail.writers) ?? joined(metadata?.writers)
    }

    private var progressLabel: String {
        if detail.isFinished { return "Read" }
        if detail.canResume, detail.pageCount > 0 {
            let pct = Int((Double(detail.pagesReadCount) / Double(detail.pageCount) * 100).rounded())
            return "\(pct)% read"
        }
        if detail.pageCount > 0 { return "\(detail.pageCount) pages" }
        return "Unread"
    }

    private var preferredSummary: String? {
        nonempty(detail.summary) ?? nonempty(metadata?.summary)
    }

    private var publicationText: String? {
        if let raw = detail.releaseDate, let date = ISO8601DateFormatter().date(from: raw) ?? dateOnly(raw) {
            if Calendar.current.component(.year, from: date) > 1 {
                return date.formatted(date: .abbreviated, time: .omitted)
            }
        }
        if let year = metadata?.releaseYear, year > 1 {
            return String(year)
        }
        return nil
    }

    private func load() async {
        async let chapterTask = try? model.chapter(accountId: accountId, id: chapter.id)
        async let metadataTask = try? model.seriesMetadata(accountId: accountId, seriesId: series.id)
        if let fresh = await chapterTask {
            detail = fresh
        }
        metadata = await metadataTask
    }

    private func mark(read: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            if read {
                try await model.markChapterRead(accountId: accountId, seriesId: series.id, chapterId: detail.id)
            } else {
                try await model.markChapterUnread(accountId: accountId, seriesId: series.id, chapterId: detail.id)
            }
            if let fresh = try? await model.chapter(accountId: accountId, id: detail.id) {
                detail = fresh
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeDownload() async {
        do {
            try model.removeDownload(chapterId: detail.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func joined(_ values: [NamedValue]?) -> String? {
        let labels = (values ?? []).map(\.label).filter { !$0.isEmpty }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    private func nonempty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    @ViewBuilder
    private func metadataRow(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)
                Text(value)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func dateOnly(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(raw.prefix(10)))
    }

    private func ageRatingText(_ value: Int?) -> String? {
        switch value {
        case 2: return "Early Childhood"
        case 3: return "Everyone"
        case 4: return "G"
        case 5: return "Everyone 10+"
        case 6: return "PG"
        case 7: return "Kids to Adults"
        case 8: return "Teen"
        case 9: return "MA15+"
        case 10: return "Mature 17+"
        case 11: return "Mature"
        case 12: return "R18+"
        case 13: return "Adults Only"
        case 14: return "X18+"
        default: return nil
        }
    }

    private func publicationStatusText(_ value: Int?) -> String? {
        switch value {
        case 0: return "Ongoing"
        case 1: return "Hiatus"
        case 2: return "Completed"
        case 3: return "Cancelled"
        case 4: return "Ended"
        default: return nil
        }
    }
}
