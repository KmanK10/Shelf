import SwiftUI
import WebKit
import ShelfCore

struct EpubReaderView: View {
    var launch: ReaderLaunch
    var startPage: Int
    var scrollAnchor: String?
    var onAdvance: (ReaderLaunch) -> Void

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var currentPage: Int
    @State private var html = ""
    @State private var htmlBaseURL: URL?
    @State private var chapters: [BookChapterItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showsTOC = false
    @State private var saveTask: Task<Void, Never>?
    @State private var didChangePage = false
    @State private var fit = PageFit.page
    @State private var textZoom = 1.0
    @State private var fitToken = 0
    @State private var loadGeneration = 0

    init(launch: ReaderLaunch, startPage: Int, scrollAnchor: String?, onAdvance: @escaping (ReaderLaunch) -> Void) {
        self.launch = launch
        self.startPage = startPage
        self.scrollAnchor = scrollAnchor
        self.onAdvance = onAdvance
        _currentPage = State(initialValue: startPage)
    }

    var body: some View {
        ReaderFrame(
            launch: launch,
            pageIndex: $currentPage,
            pageCount: max(launch.pageCount, 1),
            showsDirection: false,
            showsFit: false,
            fit: $fit,
            showsTextSize: true,
            textZoom: $textZoom,
            onResetFit: { fitToken += 1 },
            chromeVisible: true,
            onClose: close,
            onPreviousChapter: { Task { await moveChapter(forward: false) } },
            onNextChapter: { Task { await moveChapter(forward: true) } },
            onContents: chapters.isEmpty ? nil : { showsTOC = true },
            onOpenChapter: { chapter, page in openChapter(chapter, page: page) }
        ) {
            ZStack {
                if isLoading {
                    ProgressView("Loading page")
                } else if let errorMessage {
                    ContentUnavailableView("Page unavailable", systemImage: "book", description: Text(errorMessage))
                } else {
                    EpubWebView(
                        html: html,
                        baseURL: htmlBaseURL,
                        scrollAnchor: currentPage == startPage ? scrollAnchor : nil,
                        pageZoom: textZoom,
                        fitToken: fitToken
                    ) { page in
                        guard page != currentPage, page >= 0, page < max(launch.pageCount, 1) else { return }
                        currentPage = page
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemBackground))
        .onChange(of: currentPage) { _, _ in
            didChangePage = true
            Task { await loadPage() }
        }
        .sheet(isPresented: $showsTOC) {
            NavigationStack {
                List(flattenedChapters, id: \.id) { item in
                    Button(item.title) {
                        showsTOC = false
                        guard item.page != currentPage else { return }
                        currentPage = item.page
                    }
                }
                .navigationTitle("Contents")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showsTOC = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .task {
            await loadChapters()
            await loadPage()
        }
        .onDisappear {
            saveTask?.cancel()
            Task { await save(force: true) }
        }
    }

    private var flattenedChapters: [TOCEntry] {
        flatten(chapters)
    }

    private func openChapter(_ chapter: Chapter, page: Int?) {
        onAdvance(model.makeLaunch(
            chapter: chapter,
            seriesId: launch.seriesId,
            libraryId: launch.libraryId,
            seriesTitle: launch.seriesTitle,
            formatFallback: launch.format,
            forcedPage: page
        ))
    }

    private func loadPage() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            if launch.localEpubSpine != nil {
                let local = try model.localEpubPageHTML(for: launch, page: currentPage)
                guard generation == loadGeneration else { return }
                html = local.html
                htmlBaseURL = local.baseURL
            } else {
                let fragment = try await model.bookPage(chapterId: launch.chapterId, page: currentPage)
                guard generation == loadGeneration else { return }
                html = EpubHTML.document(from: fragment, scheme: model.epubScheme())
                htmlBaseURL = nil
            }
            errorMessage = nil
            scheduleSave()
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadChapters() async {
        if launch.localEpubSpine != nil {
            // Offline downloads don’t have Kavita’s TOC; spine order is enough to page.
            chapters = []
            return
        }
        chapters = (try? await model.bookChapters(chapterId: launch.chapterId)) ?? []
    }

    private func scheduleSave() {
        guard didChangePage else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await save(force: false)
        }
    }

    private func save(force: Bool) async {
        guard force || didChangePage else { return }
        await model.savePosition(
            for: launch,
            pageIndex: currentPage,
            pageCount: launch.pageCount,
            bookScrollId: nil,
            keepScroll: false
        )
    }

    private func close() {
        saveTask?.cancel()
        Task {
            await save(force: true)
            dismiss()
        }
    }

    private func moveChapter(forward: Bool) async {
        await save(force: true)
        do {
            guard let next = try await model.adjacentLaunch(after: launch, forward: forward) else { return }
            onAdvance(next)
        } catch {
            model.readerSyncError = error.localizedDescription
        }
    }

    private func flatten(_ items: [BookChapterItem], depth: Int = 0) -> [TOCEntry] {
        items.flatMap { item -> [TOCEntry] in
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (title?.isEmpty == false ? title! : "Section")
            let prefix = String(repeating: "  ", count: depth)
            var entries = [TOCEntry(id: "\(depth)-\(item.page ?? 0)-\(label)", title: prefix + label, page: item.page ?? 0)]
            entries.append(contentsOf: flatten(item.children ?? [], depth: depth + 1))
            return entries
        }
    }
}

private struct TOCEntry: Identifiable {
    var id: String
    var title: String
    var page: Int
}

struct EpubWebView: UIViewRepresentable {
    var html: String
    var baseURL: URL?
    var scrollAnchor: String?
    var pageZoom: Double
    var fitToken: Int
    var onJump: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onJump: onJump)
    }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        content.add(context.coordinator, name: "shelf")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        webView.pageZoom = CGFloat(pageZoom)
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 3
        webView.scrollView.bouncesZoom = true
        context.coordinator.anchor = scrollAnchor
        context.coordinator.fitToken = fitToken
        return webView
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "shelf")
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onJump = onJump
        context.coordinator.anchor = scrollAnchor
        webView.pageZoom = CGFloat(pageZoom)
        if context.coordinator.fitToken != fitToken {
            context.coordinator.fitToken = fitToken
            webView.pageZoom = 1
            webView.scrollView.minimumZoomScale = 1
            webView.scrollView.maximumZoomScale = 3
            webView.scrollView.setZoomScale(1, animated: false)
        }
        let renderedKey = "\(html)|\(baseURL?.absoluteString ?? "")"
        guard context.coordinator.rendered != renderedKey else { return }
        context.coordinator.rendered = renderedKey
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onJump: (Int) -> Void
        var rendered = ""
        var anchor: String?
        var fitToken = 0

        init(onJump: @escaping (Int) -> Void) {
            self.onJump = onJump
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let page: Int?
            if let number = message.body as? Int {
                page = number
            } else if let text = message.body as? String {
                page = Int(text)
            } else {
                page = nil
            }
            if let page {
                onJump(page)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.minimumZoomScale = 1
            webView.scrollView.maximumZoomScale = 3
            guard let anchor, !anchor.isEmpty else { return }
            let escaped = anchor
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            webView.evaluateJavaScript("shelfScrollTo('\(escaped)')", completionHandler: nil)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
