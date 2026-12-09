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
    @Environment(\.colorScheme) private var colorScheme
    @State private var currentPage: Int
    @State private var html = ""
    @State private var htmlBaseURL: URL?
    @State private var localFileURL: URL?
    @State private var localRootURL: URL?
    @State private var chapters: [BookChapterItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showsTOC = false
    @State private var showsChrome = true
    @State private var saveTask: Task<Void, Never>?
    @State private var didChangePage = false
    @State private var fit = PageFit.page
    @State private var textZoom = 1.0
    @State private var fitToken = 0
    @State private var loadGeneration = 0
    @State private var pageHistory: [Int] = []
    @State private var webCanGoBack = false
    @State private var webBackToken = 0

    private var usesDarkPage: Bool {
        switch model.appearance {
        case .light: return false
        case .dark: return true
        case .system: return colorScheme == .dark
        }
    }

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
            chromeVisible: showsChrome,
            canGoBack: webCanGoBack || !pageHistory.isEmpty,
            onBack: goBack,
            onClose: close,
            onPreviousChapter: { Task { await moveChapter(forward: false) } },
            onNextChapter: { Task { await moveChapter(forward: true) } },
            onContents: chapters.isEmpty ? nil : { showsTOC = true },
            onOpenChapter: { chapter, page in openChapter(chapter, page: page) }
        ) {
            GeometryReader { geo in
                // Keep inset math in one place inside the document so text and images
                // share it. Closed chrome: notch only (previously “good” for images).
                // Open chrome: notch + bar, without stacking an extra SwiftUI pad.
                let chromeTop: CGFloat = showsChrome
                    ? geo.safeAreaInsets.top + 40
                    : geo.safeAreaInsets.top
                let chromeBottom: CGFloat = showsChrome
                    ? geo.safeAreaInsets.bottom + ((webCanGoBack || !pageHistory.isEmpty) ? 96 : 72)
                    : 0
                ZStack {
                    if isLoading && html.isEmpty && localFileURL == nil {
                        ProgressView("Loading page")
                    } else if let errorMessage, html.isEmpty, localFileURL == nil {
                        ContentUnavailableView("Page unavailable", systemImage: "book", description: Text(errorMessage))
                    } else {
                        EpubWebView(
                            html: html,
                            baseURL: htmlBaseURL,
                            localFileURL: localFileURL,
                            localRootURL: localRootURL,
                            scrollAnchor: currentPage == startPage ? scrollAnchor : nil,
                            pageZoom: textZoom,
                            fitToken: fitToken,
                            usesDarkPage: usesDarkPage,
                            chromeTopInset: chromeTop,
                            chromeBottomInset: chromeBottom,
                            resourceHandler: model.makeEpubResourceHandler(accountId: launch.accountId),
                            goBackToken: webBackToken,
                            onToggleChrome: { showsChrome.toggle() },
                            onSwipePage: { forward in
                                turnPage(forward: forward)
                            },
                            onCanGoBackChange: { webCanGoBack = $0 },
                            onJump: { page in
                                jumpToPage(page)
                            }
                        )
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .ignoresSafeArea()
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .statusBarHidden(!showsChrome)
        .onChange(of: currentPage) { _, _ in
            didChangePage = true
            Task { await loadPage() }
        }
        .sheet(isPresented: $showsTOC) {
            NavigationStack {
                List(flattenedChapters, id: \.id) { item in
                    Button(item.title) {
                        showsTOC = false
                        jumpToPage(item.page)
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
            Task { await save() }
        }
    }

    private var flattenedChapters: [TOCEntry] {
        flatten(chapters)
    }

    private func turnPage(forward: Bool) {
        let next = forward ? currentPage + 1 : currentPage - 1
        guard next >= 0, next < max(launch.pageCount, 1) else { return }
        currentPage = next
    }

    private func jumpToPage(_ page: Int) {
        guard page != currentPage, page >= 0, page < max(launch.pageCount, 1) else { return }
        pageHistory.append(currentPage)
        currentPage = page
        showsChrome = true
    }

    private func goBack() {
        if webCanGoBack {
            // Prefer in-page / hyperlink history inside the web view.
            webBackToken += 1
            return
        }
        guard let previous = pageHistory.popLast() else { return }
        currentPage = previous
        showsChrome = true
    }

    private func openChapter(_ chapter: Chapter, page: Int?) {
        onAdvance(model.makeLaunch(
            accountId: launch.accountId,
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
        let hadContent = !html.isEmpty || localFileURL != nil
        if !hadContent {
            isLoading = true
        }
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            if launch.localEpubSpine != nil {
                let local = try model.localEpubPage(for: launch, page: currentPage)
                guard generation == loadGeneration else { return }
                // Load the spine file directly so the package’s own CSS/images apply.
                localFileURL = local.fileURL
                localRootURL = local.rootURL
                html = ""
                htmlBaseURL = nil
            } else {
                // Serve from memory when prefetched so swipes feel like a download.
                let fragment = try await model.bookPage(accountId: launch.accountId, chapterId: launch.chapterId, page: currentPage)
                guard generation == loadGeneration else { return }
                html = EpubHTML.document(from: fragment)
                htmlBaseURL = nil
                localFileURL = nil
                localRootURL = nil
                model.prefetchBookPages(
                    accountId: launch.accountId,
                    chapterId: launch.chapterId,
                    around: currentPage,
                    pageCount: max(launch.pageCount, 1),
                    radius: 4
                )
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
            chapters = []
            return
        }
        chapters = (try? await model.bookChapters(accountId: launch.accountId, chapterId: launch.chapterId)) ?? []
    }

    private func scheduleSave() {
        guard didChangePage else { return }
        saveTask?.cancel()
        saveTask = Task {
            // Longer debounce so fast page turns don’t spam Kavita.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard didChangePage else { return }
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
            await save()
            dismiss()
        }
    }

    private func moveChapter(forward: Bool) async {
        await save()
        do {
            guard let next = try await model.adjacentLaunch(after: launch, forward: forward) else { return }
            onAdvance(next)
        } catch {
            errorMessage = error.localizedDescription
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
    var localFileURL: URL?
    var localRootURL: URL?
    var scrollAnchor: String?
    var pageZoom: Double
    var fitToken: Int
    var usesDarkPage: Bool
    var chromeTopInset: CGFloat
    var chromeBottomInset: CGFloat
    var resourceHandler: EpubResourceSchemeHandler
    var goBackToken: Int
    var onToggleChrome: () -> Void
    var onSwipePage: (Bool) -> Void
    var onCanGoBackChange: (Bool) -> Void
    var onJump: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onJump: onJump,
            onToggleChrome: onToggleChrome,
            onSwipePage: onSwipePage,
            onCanGoBackChange: onCanGoBackChange
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        content.add(context.coordinator, name: "shelf")
        content.add(context.coordinator, name: "shelfChrome")
        content.addUserScript(WKUserScript(source: Self.interactionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        configuration.setURLSchemeHandler(resourceHandler, forURLScheme: EpubResourceSchemeHandler.scheme)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = true
        applyPageColors(to: webView)
        webView.navigationDelegate = context.coordinator
        webView.pageZoom = CGFloat(pageZoom)
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 3
        webView.scrollView.bouncesZoom = true
        context.coordinator.webView = webView
        context.coordinator.anchor = scrollAnchor
        context.coordinator.fitToken = fitToken
        context.coordinator.goBackToken = goBackToken
        context.coordinator.usesDarkPage = usesDarkPage
        context.coordinator.chromeTopInset = chromeTopInset
        context.coordinator.chromeBottomInset = chromeBottomInset
        context.coordinator.attachGestures(to: webView)
        return webView
    }

    private func applyPageColors(to webView: WKWebView) {
        let background: UIColor = usesDarkPage ? UIColor(white: 0.11, alpha: 1) : .white
        webView.backgroundColor = background
        webView.scrollView.backgroundColor = background
        webView.underPageBackgroundColor = background
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "shelf")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "shelfChrome")
        coordinator.webView = nil
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onJump = onJump
        context.coordinator.onToggleChrome = onToggleChrome
        context.coordinator.onSwipePage = onSwipePage
        context.coordinator.onCanGoBackChange = onCanGoBackChange
        context.coordinator.anchor = scrollAnchor
        context.coordinator.webView = webView
        let themeChanged = context.coordinator.usesDarkPage != usesDarkPage
        let chromeChanged = context.coordinator.chromeTopInset != chromeTopInset
            || context.coordinator.chromeBottomInset != chromeBottomInset
        context.coordinator.usesDarkPage = usesDarkPage
        context.coordinator.chromeTopInset = chromeTopInset
        context.coordinator.chromeBottomInset = chromeBottomInset
        applyPageColors(to: webView)
        webView.pageZoom = CGFloat(pageZoom)
        if context.coordinator.goBackToken != goBackToken {
            context.coordinator.goBackToken = goBackToken
            if webView.canGoBack {
                webView.goBack()
            }
        }
        if context.coordinator.fitToken != fitToken {
            context.coordinator.fitToken = fitToken
            webView.pageZoom = 1
            webView.scrollView.minimumZoomScale = 1
            webView.scrollView.maximumZoomScale = 3
            webView.scrollView.setZoomScale(1, animated: false)
        }
        if themeChanged {
            context.coordinator.applyTheme(to: webView)
        } else if chromeChanged {
            context.coordinator.applyChromeInsets(to: webView)
        }

        if let localFileURL, let localRootURL {
            let key = "file:\(localFileURL.path)"
            guard context.coordinator.rendered != key else {
                context.coordinator.publishCanGoBack(webView.canGoBack)
                return
            }
            context.coordinator.rendered = key
            webView.loadFileURL(localFileURL, allowingReadAccessTo: localRootURL)
            return
        }

        let renderedKey = "html:\(html)|\(baseURL?.absoluteString ?? "")|\(usesDarkPage)"
        guard context.coordinator.rendered != renderedKey else {
            context.coordinator.publishCanGoBack(webView.canGoBack)
            return
        }
        context.coordinator.rendered = renderedKey
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    private static var interactionScript: String {
        """
        (function () {
          if (window.__shelfInteractions) return;
          window.__shelfInteractions = true;
          document.addEventListener('click', function (event) {
            var node = event.target;
            while (node && node !== document) {
              if (node.getAttribute && node.getAttribute('kavita-page') != null) {
                event.preventDefault();
                window.webkit.messageHandlers.shelf.postMessage(node.getAttribute('kavita-page'));
                return;
              }
              if (node.tagName === 'A' || node.tagName === 'BUTTON') {
                return;
              }
              node = node.parentNode;
            }
            window.webkit.messageHandlers.shelfChrome.postMessage('toggle');
          }, true);
          function shelfScrollTo(xpath) {
            try {
              var found = document.evaluate(xpath, document, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue;
              if (found && found.scrollIntoView) found.scrollIntoView({block: 'start'});
            } catch (error) {}
          }
          window.shelfScrollTo = shelfScrollTo;
        })();
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
        var onJump: (Int) -> Void
        var onToggleChrome: () -> Void
        var onSwipePage: (Bool) -> Void
        var onCanGoBackChange: (Bool) -> Void
        weak var webView: WKWebView?
        var rendered = ""
        var anchor: String?
        var fitToken = 0
        var goBackToken = 0
        var usesDarkPage = false
        var chromeTopInset: CGFloat = 0
        var chromeBottomInset: CGFloat = 0

        init(
            onJump: @escaping (Int) -> Void,
            onToggleChrome: @escaping () -> Void,
            onSwipePage: @escaping (Bool) -> Void,
            onCanGoBackChange: @escaping (Bool) -> Void
        ) {
            self.onJump = onJump
            self.onToggleChrome = onToggleChrome
            self.onSwipePage = onSwipePage
            self.onCanGoBackChange = onCanGoBackChange
        }

        func publishCanGoBack(_ value: Bool) {
            onCanGoBackChange(value)
        }

        func applyChromeInsets(to webView: WKWebView) {
            let top = Int(chromeTopInset.rounded())
            let bottom = Int(chromeBottomInset.rounded())
            webView.evaluateJavaScript(
                """
                (function(){
                  var root = document.documentElement;
                  root.style.setProperty('--shelf-top', '\(top)px');
                  root.style.setProperty('--shelf-bottom', '\(bottom)px');
                  var style = document.getElementById('shelf-chrome');
                  if (!style) {
                    style = document.createElement('style');
                    style.id = 'shelf-chrome';
                    document.head.appendChild(style);
                  }
                  style.textContent = 'html,body{padding-top:var(--shelf-top,0px)!important;padding-bottom:var(--shelf-bottom,0px)!important;box-sizing:border-box!important;} .book-content{padding:8px 16px 20px!important;} img,svg,video{max-width:100%!important;height:auto!important;display:block;margin:0 auto;}';
                })();
                """,
                completionHandler: nil
            )
        }

        func applyTheme(to webView: WKWebView) {
            let dark = usesDarkPage ? "true" : "false"
            let top = Int(chromeTopInset.rounded())
            let bottom = Int(chromeBottomInset.rounded())
            webView.evaluateJavaScript(
                """
                (function(){
                  var dark = \(dark);
                  document.documentElement.style.colorScheme = dark ? 'dark' : 'light';
                  document.documentElement.style.setProperty('--shelf-top', '\(top)px');
                  document.documentElement.style.setProperty('--shelf-bottom', '\(bottom)px');
                  var style = document.getElementById('shelf-theme');
                  if (!style) {
                    style = document.createElement('style');
                    style.id = 'shelf-theme';
                    document.head.appendChild(style);
                  }
                  style.textContent = dark
                    ? 'html,body{background:#1C1C1E!important;color:#F2F2F7!important;padding-top:var(--shelf-top,0px)!important;padding-bottom:var(--shelf-bottom,0px)!important;box-sizing:border-box!important;} body,body *{color:#F2F2F7!important;} a,a *{color:#64D2FF!important;} .book-content{padding:8px 16px 20px!important;} img,svg,video{max-width:100%!important;height:auto!important;display:block;margin:0 auto;}'
                    : 'html,body{background:#FFFFFF!important;color:#111111!important;padding-top:var(--shelf-top,0px)!important;padding-bottom:var(--shelf-bottom,0px)!important;box-sizing:border-box!important;} body,body *{color:#111111!important;} a,a *{color:#007AFF!important;} .book-content{padding:8px 16px 20px!important;} img,svg,video{max-width:100%!important;height:auto!important;display:block;margin:0 auto;}';
                  if (!document.querySelector('meta[name=viewport]')) {
                    var meta = document.createElement('meta');
                    meta.name = 'viewport';
                    meta.content = 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=4';
                    document.head.appendChild(meta);
                  }
                })();
                """,
                completionHandler: nil
            )
        }

        func attachGestures(to webView: WKWebView) {
            let left = UISwipeGestureRecognizer(target: self, action: #selector(swipeLeft))
            left.direction = .left
            left.delegate = self
            webView.addGestureRecognizer(left)
            let right = UISwipeGestureRecognizer(target: self, action: #selector(swipeRight))
            right.direction = .right
            right.delegate = self
            webView.addGestureRecognizer(right)
        }

        @objc private func swipeLeft() { onSwipePage(true) }
        @objc private func swipeRight() { onSwipePage(false) }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "shelfChrome" {
                onToggleChrome()
                return
            }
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
            applyTheme(to: webView)
            publishCanGoBack(webView.canGoBack)
            guard let anchor, !anchor.isEmpty else { return }
            let escaped = anchor
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            webView.evaluateJavaScript("shelfScrollTo('\(escaped)')", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            publishCanGoBack(webView.canGoBack)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated else {
                decisionHandler(.allow)
                return
            }
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            // In-book resources, fragments, and local files can navigate (Back undoes them).
            if scheme == EpubResourceSchemeHandler.scheme
                || scheme == "file"
                || scheme == "about"
                || url.fragment != nil
                || url.path.contains("/book-resources")
            {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
