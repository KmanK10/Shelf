import SwiftUI
import UIKit
import ShelfCore

struct AudiobookDetailView: View {
    var accountId: String
    var item: AbsLibraryItem

    @Environment(ShelfModel.self) private var model
    @State private var detail: AbsLibraryItem
    @State private var errorMessage: String?
    @State private var isWorking = false

    init(accountId: String, item: AbsLibraryItem) {
        self.accountId = accountId
        self.item = item
        _detail = State(initialValue: item)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    AbsCoverImage(accountId: accountId, itemId: detail.id)
                        .frame(width: 132, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.title)
                            .font(.title2.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        if !detail.author.isEmpty {
                            Text(detail.author)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if !detail.seriesName.isEmpty {
                            Text(detail.seriesName)
                                .font(.subheadline)
                        }
                        Text(progressLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if detail.durationSeconds > 0 {
                            Text(detail.durationSeconds.clockLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(spacing: 10) {
                    if detail.canResume {
                        Button {
                            model.openAudiobook(detail, accountId: accountId, fromStart: false)
                        } label: {
                            Label("Resume", systemImage: "headphones")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button {
                            model.openAudiobook(detail, accountId: accountId, fromStart: true)
                        } label: {
                            Label("Start from Beginning", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            model.openAudiobook(detail, accountId: accountId, fromStart: true)
                        } label: {
                            Label(detail.isFinished ? "Listen Again" : "Listen", systemImage: "headphones")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }

                    if !detail.isFinished {
                        Button {
                            Task { await mark(finished: true) }
                        } label: {
                            Label("Mark as Finished", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if detail.isFinished || detail.canResume {
                        Button {
                            Task { await mark(finished: false) }
                        } label: {
                            Label("Mark as Unfinished", systemImage: "circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    downloadButton
                }

                if !detail.summary.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Summary")
                            .font(.headline)
                        Text(htmlSummary(detail.summary))
                            .font(.body)
                            .foregroundStyle(.primary)
                            .tint(.accentColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    metadataRow("Author", nonempty(detail.author))
                    metadataRow("Narrator", nonempty(detail.narrator))
                    metadataRow("Series", nonempty(detail.seriesName))
                    metadataRow("Publisher", nonempty(detail.media?.metadata?.publisher))
                    metadataRow("Published", nonempty(detail.media?.metadata?.publishedYear))
                    metadataRow("Genres", joined(detail.media?.metadata?.genres))
                    metadataRow("Duration", detail.durationSeconds > 0 ? detail.durationSeconds.clockLabel : nil)
                    metadataRow("Tracks", trackCountText)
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
        .navigationTitle(detail.title)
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
        if model.isAbsDownloading(itemId: detail.id) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Downloading")
                        .font(.body.weight(.semibold))
                    Spacer()
                    Text("\(Int(((model.downloadProgress(absItemId: detail.id) ?? 0) * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: model.downloadProgress(absItemId: detail.id) ?? 0)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        } else if model.isAbsDownloaded(itemId: detail.id) {
            Button {
                Task { await removeDownload() }
            } label: {
                Label("Remove Download", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
        } else {
            Button {
                Task { await download() }
            } label: {
                Label("Download", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
        }
    }

    private var progressLabel: String {
        if detail.isFinished { return "Finished" }
        if detail.canResume, let fraction = detail.progressFraction {
            let pct = Int((fraction * 100).rounded())
            return "\(pct)% listened"
        }
        return "Not started"
    }

    private var trackCountText: String? {
        if let count = detail.media?.chapters?.count, count > 0 {
            return "\(count) chapters"
        }
        if let count = detail.media?.numTracks, count > 0 {
            return "\(count)"
        }
        if let count = detail.media?.audioFiles?.count, count > 0 {
            return "\(count)"
        }
        if let count = detail.media?.tracks?.count, count > 0 {
            return "\(count)"
        }
        return nil
    }

    private func load() async {
        if let fresh = try? await model.absItem(accountId: accountId, itemId: item.id) {
            detail = fresh
        }
    }

    private func mark(finished: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.markAbsFinished(accountId: accountId, itemId: detail.id, finished: finished)
            if let fresh = try? await model.absItem(accountId: accountId, itemId: detail.id) {
                detail = fresh
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func download() async {
        do {
            _ = try await model.downloadAbsItem(detail, accountId: accountId)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeDownload() async {
        do {
            try model.removeAbsDownload(itemId: detail.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func joined(_ values: [String]?) -> String? {
        let labels = (values ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    private func nonempty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Audiobookshelf descriptions are often HTML; render tags instead of showing them raw.
    private func htmlSummary(_ raw: String) -> AttributedString {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AttributedString() }
        guard trimmed.contains("<"),
              let data = """
              <meta charset="utf-8">\(trimmed)
              """.data(using: .utf8),
              let ns = try? NSAttributedString(
                data: data,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
              )
        else {
            return AttributedString(trimmed)
        }
        let styled = NSMutableAttributedString(attributedString: ns)
        let range = NSRange(location: 0, length: styled.length)
        styled.addAttribute(.font, value: UIFont.preferredFont(forTextStyle: .body), range: range)
        styled.addAttribute(.foregroundColor, value: UIColor.label, range: range)
        return AttributedString(styled)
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
}

struct AudiobookMenu: View {
    var item: AbsLibraryItem
    var isDownloaded: Bool
    var isDownloading: Bool
    var downloadProgress: Double? = nil
    var onListen: (Bool) -> Void
    var onMarkFinished: () -> Void
    var onMarkUnfinished: () -> Void
    var onDownload: () -> Void
    var onRemoveDownload: () -> Void

    var body: some View {
        Menu {
            if item.canResume {
                Button("Resume") { onListen(false) }
            }
            Button("Start from Beginning") { onListen(true) }
            if !item.isFinished {
                Button("Mark as Finished", action: onMarkFinished)
            }
            if item.isFinished || item.canResume {
                Button("Mark as Unfinished", action: onMarkUnfinished)
            }
            if isDownloading {
                Text("Downloading…")
            } else if isDownloaded {
                Button("Remove Download", role: .destructive, action: onRemoveDownload)
            } else {
                Button("Download", action: onDownload)
            }
        } label: {
            if isDownloading {
                ProgressView(value: downloadProgress ?? 0)
                    .progressViewStyle(.circular)
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .disabled(isDownloading)
        .accessibilityLabel("Actions")
    }
}

extension Double {
    var clockLabel: String {
        guard isFinite, !isNaN else { return "0:00" }
        let total = Int(self.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
