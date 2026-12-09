import SwiftUI
import UIKit
import ShelfCore

enum PageFit: String, CaseIterable, Identifiable {
    case page
    case width
    case height

    var id: String { rawValue }

    var title: String {
        switch self {
        case .page: return "Fit page"
        case .width: return "Fit width"
        case .height: return "Fit height"
        }
    }
}

/// Top and bottom reader bars, plus Kavita bookmarks and the chapter list.
struct ReaderFrame<Content: View>: View {
    var launch: ReaderLaunch
    @Binding var pageIndex: Int
    var pageCount: Int
    var showsDirection: Bool
    var showsFit: Bool
    @Binding var fit: PageFit
    var showsTextSize: Bool
    @Binding var textZoom: Double
    var onResetFit: () -> Void
    var chromeVisible: Bool
    var canGoBack: Bool = false
    var onBack: (() -> Void)? = nil
    var onClose: () -> Void
    var onPreviousChapter: () -> Void
    var onNextChapter: () -> Void
    var onContents: (() -> Void)?
    var onOpenChapter: (Chapter, Int?) -> Void
    @ViewBuilder var content: () -> Content

    @Environment(ShelfModel.self) private var model
    @State private var bookmarks: [PageBookmark] = []
    @State private var showsBookmarks = false
    @State private var showsChapters = false
    @State private var actionError: String?

    private var count: Int { max(pageCount, 1) }

    private var percentText: String {
        let pct = Int((Double(pageIndex + 1) / Double(count) * 100).rounded())
        return "\(min(100, max(1, pct)))%"
    }

    private var currentBookmark: PageBookmark? {
        bookmarks.first { $0.chapterId == launch.chapterId && $0.page == pageIndex && ($0.imageOffset ?? 0) == 0 }
    }

    var body: some View {
        // Chrome overlays the page — it must not inset/crop the reader content.
        // Material fills the notch/home-indicator; controls stay in the safe area.
        content()
            .overlay(alignment: .top) {
                if chromeVisible {
                    topBar
                }
            }
            .overlay(alignment: .bottom) {
                if chromeVisible {
                    bottomBar
                }
            }
            .sheet(isPresented: $showsBookmarks) {
                BookmarksSheet(bookmarks: bookmarks) { bookmark in
                    showsBookmarks = false
                    jump(to: bookmark)
                }
            }
            .sheet(isPresented: $showsChapters) {
                ChaptersSheet(accountId: launch.accountId, seriesId: launch.seriesId, currentChapterId: launch.chapterId) { chapter in
                    showsChapters = false
                    guard chapter.id != launch.chapterId else { return }
                    onOpenChapter(chapter, nil)
                }
            }
            .alert("Couldn’t update Kavita", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .task(id: launch.chapterId) {
                await reloadBookmarks()
            }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Close")
            VStack(alignment: .leading, spacing: 1) {
                Text(launch.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(launch.seriesTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(percentText)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .accessibilityLabel("\(percentText) through this book")
            Button(action: toggleBookmark) {
                Image(systemName: currentBookmark == nil ? "bookmark" : "bookmark.fill")
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel(currentBookmark == nil ? "Bookmark page" : "Remove bookmark")
            Button {
                showsChapters = true
            } label: {
                Image(systemName: "list.bullet")
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Chapters")
            Button {
                showsBookmarks = true
            } label: {
                Image(systemName: "bookmark.square")
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Bookmarks")
            if onContents != nil || showsDirection {
                Menu {
                    if let onContents {
                        Button("Contents", action: onContents)
                    }
                    if showsDirection {
                        Button(model.readingDirection == .rightToLeft ? "Left to right" : "Right to left") {
                            model.readingDirection = model.readingDirection == .leftToRight ? .rightToLeft : .leftToRight
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        // Keep controls clear of the notch in landscape; material still spans edge-to-edge.
        .safeAreaPadding(.top)
        .safeAreaPadding(.horizontal)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: [.top, .leading, .trailing])
        }
        .ignoresSafeArea(edges: [.leading, .trailing])
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if canGoBack, let onBack {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            if showsFit {
                HStack(spacing: 6) {
                    ForEach(PageFit.allCases) { mode in
                        Button {
                            fit = mode
                            onResetFit()
                        } label: {
                            Text(mode.title)
                                .font(.caption.weight(fit == mode ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(fit == mode ? Color.primary.opacity(0.16) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if showsTextSize {
                HStack(spacing: 16) {
                    Button("Smaller") { textZoom = max(0.8, textZoom - 0.15) }
                    Button("Fit") { textZoom = 1; onResetFit() }
                    Button("Larger") { textZoom = min(1.8, textZoom + 0.15) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
            }
            HStack(spacing: 4) {
                Button(action: onPreviousChapter) {
                    Image(systemName: "chevron.backward.2")
                        .frame(width: 40, height: 36)
                }
                .accessibilityLabel("Previous chapter")
                Button {
                    pageIndex = max(0, pageIndex - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 40, height: 36)
                }
                .disabled(pageIndex <= 0)
                .accessibilityLabel("Previous page")
                Spacer(minLength: 4)
                Text("\(pageIndex + 1) / \(count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button {
                    pageIndex = min(count - 1, pageIndex + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 40, height: 36)
                }
                .disabled(pageIndex >= count - 1)
                .accessibilityLabel("Next page")
                Button(action: onNextChapter) {
                    Image(systemName: "chevron.forward.2")
                        .frame(width: 40, height: 36)
                }
                .accessibilityLabel("Next chapter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .safeAreaPadding(.bottom)
        .safeAreaPadding(.horizontal)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: [.bottom, .leading, .trailing])
        }
        .ignoresSafeArea(edges: [.leading, .trailing])
    }

    private func toggleBookmark() {
        Task {
            do {
                if let currentBookmark {
                    try await model.removeBookmark(accountId: launch.accountId, currentBookmark)
                } else {
                    try await model.addBookmark(
                        accountId: launch.accountId,
                        seriesId: launch.seriesId,
                        volumeId: launch.volumeId,
                        chapterId: launch.chapterId,
                        page: pageIndex
                    )
                }
                await reloadBookmarks()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func reloadBookmarks() async {
        bookmarks = (try? await model.seriesBookmarks(accountId: launch.accountId, seriesId: launch.seriesId)) ?? []
    }

    private func jump(to bookmark: PageBookmark) {
        if bookmark.chapterId == launch.chapterId {
            pageIndex = min(max(0, bookmark.page), count - 1)
            return
        }
        Task {
            guard let chapter = try? await model.chapter(accountId: launch.accountId, id: bookmark.chapterId) else { return }
            onOpenChapter(chapter, bookmark.page)
        }
    }
}

private struct BookmarksSheet: View {
    var bookmarks: [PageBookmark]
    var onSelect: (PageBookmark) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if bookmarks.isEmpty {
                    ContentUnavailableView("No bookmarks", systemImage: "bookmark", description: Text("Bookmark a page from the reader menu. Kavita keeps it with this series."))
                } else {
                    List(bookmarks, id: \.listID) { bookmark in
                        Button {
                            onSelect(bookmark)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bookmark.chapterTitle?.isEmpty == false ? bookmark.chapterTitle! : "Page \(bookmark.page + 1)")
                                    .foregroundStyle(.primary)
                                Text("Page \(bookmark.page + 1)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Bookmarks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ChaptersSheet: View {
    var accountId: String?
    var seriesId: Int
    var currentChapterId: Int
    var onSelect: (Chapter) -> Void

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var volumes: [Volume] = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                ForEach(volumes) { volume in
                    Section(volume.displayTitle) {
                        ForEach(volume.chapters ?? []) { chapter in
                            Button {
                                onSelect(chapter)
                            } label: {
                                HStack {
                                    Text(chapter.displayTitle)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if chapter.id == currentChapterId {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chapters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                do {
                    volumes = try await model.volumes(accountId: accountId, seriesId: seriesId)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
