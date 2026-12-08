import SwiftUI
import ShelfCore

struct ChapterDetailView: View {
    var series: Series
    var chapter: Chapter

    @Environment(ShelfModel.self) private var model
    @State private var detail: Chapter
    @State private var metadata: SeriesMetadata?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var shareFile: SharedFile?

    init(series: Series, chapter: Chapter) {
        self.series = series
        self.chapter = chapter
        _detail = State(initialValue: chapter)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                CoverImage(kind: .chapter(detail.id))
                    .frame(width: 180, height: 270)
                    .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    Text(detail.displayTitle)
                        .font(.title2.weight(.semibold))
                    Text(series.displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 10) {
                    if detail.canResume {
                        actionButton("Resume", systemImage: "book") {
                            model.open(chapter: detail, series: series, fromStart: false)
                        }
                    }
                    actionButton("Start from Beginning", systemImage: "arrow.counterclockwise") {
                        model.open(chapter: detail, series: series, fromStart: true)
                    }
                    if !detail.isFinished {
                        actionButton("Mark as Read", systemImage: "checkmark.circle") {
                            Task { await mark(read: true) }
                        }
                    }
                    if detail.pagesReadCount > 0 {
                        actionButton("Mark as Unread", systemImage: "circle") {
                            Task { await mark(read: false) }
                        }
                    }
                    actionButton("Download", systemImage: "square.and.arrow.down") {
                        Task { await download() }
                    }
                }
                .disabled(isWorking)

                if let summary = preferredSummary {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Summary")
                            .font(.headline)
                        Text(summary)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    metadataRow("Author", joined(detail.writers) ?? joined(metadata?.writers))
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
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
        }
        .task {
            await load()
        }
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .padding(.horizontal, 14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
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
        async let chapterTask = try? model.chapter(id: chapter.id)
        async let metadataTask = try? model.seriesMetadata(seriesId: series.id)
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
                try await model.markChapterRead(seriesId: series.id, chapterId: detail.id)
            } else {
                try await model.markChapterUnread(seriesId: series.id, chapterId: detail.id)
            }
            if let fresh = try? await model.chapter(id: detail.id) {
                detail = fresh
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func download() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let url = try await model.downloadChapterFile(detail)
            shareFile = SharedFile(url: url)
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
