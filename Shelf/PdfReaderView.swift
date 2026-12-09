import SwiftUI
import PDFKit
import ShelfCore

struct PdfReaderView: View {
    var launch: ReaderLaunch
    var startPage: Int
    var onAdvance: (ReaderLaunch) -> Void

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var document: PDFDocument?
    @State private var currentPage: Int
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var didChangePage = false
    @State private var saveTask: Task<Void, Never>?
    @State private var fit = PageFit.page
    @State private var fitToken = 0
    @State private var textZoom = 1.0

    init(launch: ReaderLaunch, startPage: Int, onAdvance: @escaping (ReaderLaunch) -> Void) {
        self.launch = launch
        self.startPage = startPage
        self.onAdvance = onAdvance
        _currentPage = State(initialValue: startPage)
    }

    var body: some View {
        ReaderFrame(
            launch: launch,
            pageIndex: $currentPage,
            pageCount: document?.pageCount ?? max(launch.pageCount, 1),
            showsDirection: true,
            showsFit: true,
            fit: $fit,
            showsTextSize: false,
            textZoom: $textZoom,
            onResetFit: { fitToken += 1 },
            chromeVisible: true,
            onClose: close,
            onPreviousChapter: { Task { await moveChapter(forward: false) } },
            onNextChapter: { Task { await moveChapter(forward: true) } },
            onContents: nil,
            onOpenChapter: { chapter, page in openChapter(chapter, page: page) }
        ) {
            ZStack {
                if isLoading {
                    ProgressView("Loading PDF")
                } else if let errorMessage {
                    ContentUnavailableView("PDF unavailable", systemImage: "doc", description: Text(errorMessage))
                } else if let document {
                    PDFKitView(
                        document: document,
                        pageIndex: currentPage,
                        fit: fit,
                        fitToken: fitToken,
                        rightToLeft: model.readingDirection == .rightToLeft
                    ) { page in
                        guard page != currentPage else { return }
                        currentPage = page
                        didChangePage = true
                        scheduleSave()
                    }
                    .id(model.readingDirection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
        .task { await load() }
        .onChange(of: currentPage) { _, _ in
            didChangePage = true
            scheduleSave()
        }
        .onDisappear {
            saveTask?.cancel()
            Task { await save() }
        }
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

    private func load() async {
        do {
            let data = try await model.pdfData(accountId: launch.accountId, chapterId: launch.chapterId, localFileURL: launch.localFileURL)
            guard let document = PDFDocument(data: data), document.pageCount > 0 else {
                errorMessage = "Kavita did not return a readable PDF."
                isLoading = false
                return
            }
            self.document = document
            if startPage >= document.pageCount {
                currentPage = document.pageCount - 1
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard didChangePage, let document else { return }
        await model.savePosition(
            for: launch,
            pageIndex: currentPage,
            pageCount: document.pageCount,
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
            model.readerSyncError = error.localizedDescription
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    var document: PDFDocument
    var pageIndex: Int
    var fit: PageFit
    var fitToken: Int
    var rightToLeft: Bool
    var onPageChange: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChange: onPageChange, startPage: pageIndex)
    }

    func makeUIView(context: Context) -> FittingPDFView {
        let view = FittingPDFView()
        view.document = document
        view.autoScales = false
        view.displayMode = .singlePage
        view.displayDirection = .horizontal
        view.usePageViewController(true, withViewOptions: nil)
        view.backgroundColor = .black
        view.semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
        view.fit = fit
        let index = min(max(0, pageIndex), max(document.pageCount - 1, 0))
        if let page = document.page(at: index) {
            view.go(to: page)
        }
        view.applyFit()
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged,
            object: view
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.scaleChanged(_:)),
            name: .PDFViewScaleChanged,
            object: view
        )
        context.coordinator.view = view
        context.coordinator.fitToken = fitToken
        return view
    }

    func updateUIView(_ view: FittingPDFView, context: Context) {
        context.coordinator.onPageChange = onPageChange
        view.semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
        if view.fit != fit || context.coordinator.fitToken != fitToken {
            context.coordinator.fitToken = fitToken
            view.fit = fit
            view.lockToFit = true
            view.applyFit()
        }
        let index = min(max(0, pageIndex), max(document.pageCount - 1, 0))
        if let page = document.page(at: index),
           view.document?.index(for: view.currentPage ?? page) != index {
            context.coordinator.ignoreNext = true
            view.go(to: page)
        }
    }

    final class Coordinator: NSObject {
        var onPageChange: (Int) -> Void
        var startPage: Int
        var ignoreFirst = true
        var ignoreNext = false
        var fitToken = 0
        weak var view: FittingPDFView?

        init(onPageChange: @escaping (Int) -> Void, startPage: Int) {
            self.onPageChange = onPageChange
            self.startPage = startPage
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func scaleChanged(_ notification: Notification) {
            guard let view, !view.applyingFit else { return }
            view.lockToFit = false
        }

        @objc func pageChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView,
                  let page = view.currentPage,
                  let document = view.document
            else { return }
            let index = document.index(for: page)
            if ignoreNext {
                ignoreNext = false
                return
            }
            if ignoreFirst {
                ignoreFirst = false
                if index == startPage { return }
            }
            onPageChange(index)
        }
    }
}

final class FittingPDFView: PDFView {
    var fit: PageFit = .page
    var lockToFit = true
    var applyingFit = false
    private var laidOutSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 1, size.height > 1, size != laidOutSize else { return }
        laidOutSize = size
        if lockToFit {
            applyFit()
        }
    }

    func applyFit() {
        guard currentPage != nil, bounds.width > 1, bounds.height > 1 else { return }
        applyingFit = true
        autoScales = false
        // Lower the floor first so an old pinched scale cannot clamp the new fit.
        minScaleFactor = 0.01
        maxScaleFactor = 10
        let pageScale = scaleFactorForSizeToFit
        let page = currentPage!
        let pageRect = page.bounds(for: displayBox)
        let widthScale = pageRect.width > 0 ? bounds.width / pageRect.width : pageScale
        let heightScale = pageRect.height > 0 ? bounds.height / pageRect.height : pageScale
        let scale: CGFloat
        switch fit {
        case .page:
            // Same result as the first open: PDFKit’s size-to-fit (whole page visible).
            scale = pageScale > 0 ? pageScale : min(widthScale, heightScale)
        case .width:
            scale = widthScale
        case .height:
            scale = heightScale
        }
        maxScaleFactor = max(scale * 5, pageScale * 5, 5)
        scaleFactor = scale
        minScaleFactor = min(scale, pageScale > 0 ? pageScale : scale)
        applyingFit = false
    }
}
