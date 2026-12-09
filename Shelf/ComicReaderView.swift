import SwiftUI
import UIKit
import ShelfCore

struct ComicReaderView: View {
    var launch: ReaderLaunch
    var startPage: Int
    var onAdvance: (ReaderLaunch) -> Void

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var currentPage: Int
    @State private var showsChrome = true
    @State private var saveTask: Task<Void, Never>?
    @State private var didChangePage = false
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
            pageCount: max(launch.pageCount, 1),
            showsDirection: true,
            showsFit: true,
            fit: $fit,
            showsTextSize: false,
            textZoom: $textZoom,
            onResetFit: { fitToken += 1 },
            chromeVisible: showsChrome,
            onClose: close,
            onPreviousChapter: { Task { await moveChapter(forward: false) } },
            onNextChapter: { Task { await moveChapter(forward: true) } },
            onContents: nil,
            onOpenChapter: { chapter, page in openChapter(chapter, page: page) }
        ) {
            // Keep the page view in the chrome-free rect so Fit page/width/height
            // use the real readable size (not the area under the bars).
            GeometryReader { geo in
                let topReserve = showsChrome ? geo.safeAreaInsets.top + 56 : 0
                let bottomReserve = showsChrome ? geo.safeAreaInsets.bottom + 108 : 0
                ComicPageControllerRepresentable(
                    pageCount: max(launch.pageCount, 1),
                    pageIndex: currentPage,
                    fit: fit,
                    fitToken: fitToken,
                    rightToLeft: model.readingDirection == .rightToLeft,
                    loadImage: { page in
                        await model.pageImage(
                            chapterId: launch.chapterId,
                            page: page,
                            localPageURLs: launch.localPageURLs
                        )
                    },
                    onPageChange: { page in
                        guard page != currentPage else { return }
                        currentPage = page
                    },
                    onToggleChrome: { showsChrome.toggle() }
                )
                .padding(.top, topReserve)
                .padding(.bottom, bottomReserve)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id("\(model.readingDirection)")
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(!showsChrome)
        .onChange(of: currentPage) { _, _ in
            didChangePage = true
            scheduleSave()
        }
        .onChange(of: showsChrome) { _, _ in fitToken += 1 }
        .onDisappear {
            saveTask?.cancel()
            Task { await save(keepScroll: false) }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await save(keepScroll: false)
        }
    }

    private func save(keepScroll: Bool) async {
        guard didChangePage else { return }
        await model.savePosition(
            for: launch,
            pageIndex: currentPage,
            pageCount: launch.pageCount,
            bookScrollId: nil,
            keepScroll: keepScroll
        )
    }

    private func close() {
        saveTask?.cancel()
        Task {
            await save(keepScroll: false)
            dismiss()
        }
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

    private func moveChapter(forward: Bool) async {
        await save(keepScroll: false)
        do {
            guard let next = try await model.adjacentLaunch(after: launch, forward: forward) else { return }
            onAdvance(next)
        } catch {
            model.readerSyncError = error.localizedDescription
        }
    }
}

struct ComicPageControllerRepresentable: UIViewControllerRepresentable {
    var pageCount: Int
    var pageIndex: Int
    var fit: PageFit
    var fitToken: Int
    var rightToLeft: Bool
    var loadImage: (Int) async -> UIImage?
    var onPageChange: (Int) -> Void
    var onToggleChrome: () -> Void

    func makeUIViewController(context: Context) -> ComicReaderController {
        let controller = ComicReaderController(pageCount: pageCount, startPage: pageIndex, rightToLeft: rightToLeft)
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        controller.fit = fit
        context.coordinator.fitToken = fitToken
        return controller
    }

    func updateUIViewController(_ controller: ComicReaderController, context: Context) {
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        if controller.fit != fit || context.coordinator.fitToken != fitToken {
            context.coordinator.fitToken = fitToken
            controller.resetFit(fit)
        }
        controller.show(page: pageIndex)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var fitToken = 0
    }
}

final class ComicReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    let pageCount: Int
    let startPage: Int
    let rightToLeft: Bool
    var loadImage: ((Int) async -> UIImage?)?
    var onPageChange: ((Int) -> Void)?
    var onToggleChrome: (() -> Void)?
    var fit: PageFit = .page

    private let pageViewController: UIPageViewController

    init(pageCount: Int, startPage: Int, rightToLeft: Bool) {
        self.pageCount = max(pageCount, 1)
        self.startPage = min(max(0, startPage), max(pageCount, 1) - 1)
        self.rightToLeft = rightToLeft
        pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal
        )
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        pageViewController.dataSource = self
        pageViewController.delegate = self
        pageViewController.view.semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
        addChild(pageViewController)
        view.addSubview(pageViewController.view)
        pageViewController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pageViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            pageViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        pageViewController.didMove(toParent: self)
        let first = makePage(startPage)
        pageViewController.setViewControllers([first], direction: .forward, animated: false)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = (viewController as? ZoomPageController)?.index else { return nil }
        let next = page - 1
        guard next >= 0 else { return nil }
        return makePage(next)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = (viewController as? ZoomPageController)?.index else { return nil }
        let next = page + 1
        guard next < pageCount else { return nil }
        return makePage(next)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let page = pageViewController.viewControllers?.first as? ZoomPageController else { return }
        onPageChange?(page.index)
    }

    func resetFit(_ fit: PageFit) {
        self.fit = fit
        for case let page as ZoomPageController in pageViewController.viewControllers ?? [] {
            page.apply(fit: fit, resetZoom: true)
        }
        setPagingEnabled(true)
    }

    func show(page index: Int) {
        guard let current = pageViewController.viewControllers?.first as? ZoomPageController else { return }
        guard current.index != index, index >= 0, index < pageCount else { return }
        let direction: UIPageViewController.NavigationDirection = index > current.index ? .forward : .reverse
        let page = makePage(index)
        pageViewController.setViewControllers([page], direction: direction, animated: true)
    }

    func setPagingEnabled(_ enabled: Bool) {
        pageViewController.dataSource = enabled ? self : nil
        for subview in pageViewController.view.subviews {
            guard let scroll = subview as? UIScrollView else { continue }
            scroll.isScrollEnabled = enabled
            scroll.pinchGestureRecognizer?.isEnabled = false
        }
    }

    private func makePage(_ index: Int) -> ZoomPageController {
        let page = ZoomPageController(index: index)
        page.fit = fit
        page.loadImage = { [weak self] in
            await self?.loadImage?(index)
        }
        page.onZoomed = { [weak self] zoomed in
            self?.setPagingEnabled(!zoomed)
        }
        page.onSingleTap = { [weak self] in
            self?.onToggleChrome?()
        }
        return page
    }
}

final class ZoomPageController: UIViewController, UIScrollViewDelegate {
    let index: Int
    var fit: PageFit = .page
    var loadImage: (() async -> UIImage?)?
    var onZoomed: ((Bool) -> Void)?
    var onSingleTap: (() -> Void)?

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var userZoomed = false
    private var isZooming = false
    private var laidOutSize: CGSize = .zero
    private var pendingFitReset = false

    init(index: Int) {
        self.index = index
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .black
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bouncesZoom = true
        // Frame is set to the pixel point size; zoom handles fitting. Aspect-fit here
        // would fight the zoom math and look massively oversized.
        imageView.contentMode = .center
        view.addSubview(scrollView)
        scrollView.addSubview(imageView)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        spinner.startAnimating()
        Task { @MainActor in
            let image = await loadImage?()
            spinner.stopAnimating()
            imageView.image = image
            userZoomed = false
            // Bounds may still be zero; force a fit once layout catches up.
            pendingFitReset = true
            laidOutSize = .zero
            layoutImage(resetZoom: true)
        }
    }

    func apply(fit: PageFit, resetZoom: Bool) {
        self.fit = fit
        if resetZoom {
            userZoomed = false
            pendingFitReset = true
        }
        layoutImage(resetZoom: resetZoom || !userZoomed)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 1, size.height > 1, !isZooming else { return }
        let sizeChanged = size != laidOutSize
        guard sizeChanged || pendingFitReset || (imageView.image != nil && scrollView.zoomScale <= 1.01 && !userZoomed) else {
            return
        }
        laidOutSize = size
        layoutImage(resetZoom: pendingFitReset || !userZoomed)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        isZooming = true
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
        let zoomed = scrollView.zoomScale > baseFitScale() * 1.04
        onZoomed?(zoomed)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isZooming = false
        let target = baseFitScale()
        let nearFit = scale <= target * 1.08
        userZoomed = !nearFit
        if nearFit {
            scrollView.setZoomScale(target, animated: true)
            userZoomed = false
        }
        centerImage()
        onZoomed?(userZoomed)
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        let fitScale = baseFitScale()
        if userZoomed || scrollView.zoomScale > fitScale * 1.08 {
            userZoomed = false
            scrollView.setZoomScale(fitScale, animated: true)
            onZoomed?(false)
            return
        }
        userZoomed = true
        onZoomed?(true)
        let point = recognizer.location(in: imageView)
        let target = min(fitScale * 2.5, scrollView.maximumZoomScale)
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
    }

    private func pointSize(for image: UIImage) -> CGSize {
        // UIImage.size is already in points; keep a sane minimum so empty images don't NaN.
        CGSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
    }

    /// Fit page = whole image visible. Fit width = fill width. Fit height = fill height.
    private func baseFitScale() -> CGFloat {
        guard let image = imageView.image else { return 1 }
        let imageSize = pointSize(for: image)
        let bounds = scrollView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return 1 }
        let widthScale = bounds.width / imageSize.width
        let heightScale = bounds.height / imageSize.height
        switch fit {
        case .page:
            return min(widthScale, heightScale)
        case .width:
            return widthScale
        case .height:
            return heightScale
        }
    }

    private func layoutImage(resetZoom: Bool) {
        guard let image = imageView.image else { return }
        let bounds = scrollView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else {
            pendingFitReset = true
            return
        }

        let imageSize = pointSize(for: image)
        imageView.bounds = CGRect(origin: .zero, size: imageSize)
        imageView.frame = CGRect(origin: .zero, size: imageSize)
        scrollView.contentSize = imageSize

        let fitScale = baseFitScale()
        // Always open the floor before applying fit so a default zoomScale of 1
        // (or a prior pinch) cannot leave the page ~5× too large.
        scrollView.minimumZoomScale = 0.01
        scrollView.maximumZoomScale = max(fitScale * 5, fitScale + 0.01, 1)

        let shouldReset = resetZoom || pendingFitReset || !userZoomed
        if shouldReset {
            userZoomed = false
            scrollView.zoomScale = fitScale
            onZoomed?(false)
        } else if scrollView.zoomScale < fitScale - 0.001 {
            scrollView.zoomScale = fitScale
        } else if scrollView.zoomScale > fitScale * 1.01 && !userZoomed {
            scrollView.zoomScale = fitScale
        }

        scrollView.minimumZoomScale = fitScale
        pendingFitReset = false
        centerImage()
    }

    private func centerImage() {
        let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) * 0.5, 0)
        let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: scrollView.contentSize.width * 0.5 + offsetX,
            y: scrollView.contentSize.height * 0.5 + offsetY
        )
    }
}
