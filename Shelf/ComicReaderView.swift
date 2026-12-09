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
            ComicPageControllerRepresentable(
                pageCount: max(launch.pageCount, 1),
                pageIndex: currentPage,
                fit: fit,
                fitToken: fitToken,
                rightToLeft: model.readingDirection == .rightToLeft,
                // Fit page uses this readable rect so the whole comic page letterboxes
                // inside the chrome, instead of matching Fit width under the bars.
                chromeInsets: showsChrome
                    ? UIEdgeInsets(top: 52, left: 0, bottom: 96, right: 0)
                    : .zero,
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
            .id("\(model.readingDirection)")
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(!showsChrome)
        .onChange(of: currentPage) { _, _ in scheduleSave() }
        .onChange(of: showsChrome) { _, _ in fitToken += 1 }
        .onDisappear { saveTask?.cancel(); Task { await save(keepScroll: false) } }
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
        guard currentPage != startPage else { return }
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
    var chromeInsets: UIEdgeInsets
    var loadImage: (Int) async -> UIImage?
    var onPageChange: (Int) -> Void
    var onToggleChrome: () -> Void

    func makeUIViewController(context: Context) -> ComicReaderController {
        let controller = ComicReaderController(pageCount: pageCount, startPage: pageIndex, rightToLeft: rightToLeft)
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        controller.fit = fit
        controller.chromeInsets = chromeInsets
        context.coordinator.fitToken = fitToken
        return controller
    }

    func updateUIViewController(_ controller: ComicReaderController, context: Context) {
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        let insetsChanged = controller.chromeInsets != chromeInsets
        controller.chromeInsets = chromeInsets
        if controller.fit != fit || context.coordinator.fitToken != fitToken || insetsChanged {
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
    var chromeInsets: UIEdgeInsets = .zero {
        didSet {
            for case let page as ZoomPageController in pageViewController.viewControllers ?? [] {
                page.chromeInsets = chromeInsets
            }
        }
    }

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
            page.chromeInsets = chromeInsets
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
        page.chromeInsets = chromeInsets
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
    var chromeInsets: UIEdgeInsets = .zero {
        didSet {
            guard oldValue != chromeInsets else { return }
            applyChromeInsets()
            if isViewLoaded {
                laidOutSize = .zero
                layoutImage(resetZoom: !userZoomed)
            }
        }
    }
    var loadImage: (() async -> UIImage?)?
    var onZoomed: ((Bool) -> Void)?
    var onSingleTap: (() -> Void)?

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var userZoomed = false
    private var isZooming = false
    private var laidOutSize: CGSize = .zero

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
        imageView.contentMode = .scaleAspectFit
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
        applyChromeInsets()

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
            layoutImage(resetZoom: true)
        }
    }

    func apply(fit: PageFit, resetZoom: Bool) {
        self.fit = fit
        applyChromeInsets()
        if resetZoom {
            userZoomed = false
        }
        layoutImage(resetZoom: resetZoom || !userZoomed)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 0, size.height > 0, size != laidOutSize, !isZooming else { return }
        laidOutSize = size
        applyChromeInsets()
        layoutImage(resetZoom: !userZoomed)
    }

    private func applyChromeInsets() {
        scrollView.contentInset = chromeInsets
        scrollView.verticalScrollIndicatorInsets = chromeInsets
        scrollView.horizontalScrollIndicatorInsets = chromeInsets
    }

    /// Visible area after reader chrome insets — Fit page letterboxes into this rect.
    private func readableSize() -> CGSize {
        let bounds = scrollView.bounds
        return CGSize(
            width: max(1, bounds.width - chromeInsets.left - chromeInsets.right),
            height: max(1, bounds.height - chromeInsets.top - chromeInsets.bottom)
        )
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

    /// Scale that maps the full-resolution image into the scroll view for the current fit mode.
    /// Fit page letterboxes the whole comic into the chrome-free readable rect.
    /// Fit width fills the full view width (can scroll vertically under/around chrome).
    private func baseFitScale() -> CGFloat {
        guard let image = imageView.image, image.size.width > 1, image.size.height > 1 else { return 1 }
        let full = scrollView.bounds.size
        guard full.width > 1, full.height > 1 else { return 1 }
        let readable = readableSize()
        switch fit {
        case .page:
            let widthScale = readable.width / image.size.width
            let heightScale = readable.height / image.size.height
            return min(widthScale, heightScale)
        case .width:
            return full.width / image.size.width
        case .height:
            return readable.height / image.size.height
        }
    }

    private func fittedScale() -> CGFloat { baseFitScale() }

    private func layoutImage(resetZoom: Bool) {
        guard let image = imageView.image, scrollView.bounds.width > 1, scrollView.bounds.height > 1 else { return }
        imageView.frame = CGRect(origin: .zero, size: image.size)
        let fitScale = baseFitScale()
        // Drop the floor first so an old pinched zoom cannot clamp Fit page upward.
        scrollView.minimumZoomScale = 0.01
        scrollView.maximumZoomScale = max(fitScale * 5, 5)
        if resetZoom {
            userZoomed = false
            scrollView.setZoomScale(fitScale, animated: false)
            onZoomed?(false)
        } else if scrollView.zoomScale < fitScale - 0.001 {
            scrollView.setZoomScale(fitScale, animated: false)
        }
        scrollView.minimumZoomScale = fitScale
        centerImage()
    }

    private func centerImage() {
        // Letterbox inside the chrome-free readable rect. contentInset shifts the
        // visible window; centering uses that smaller size so Fit page isn’t under the bars.
        let readable = readableSize()
        let offsetX = max((readable.width - scrollView.contentSize.width) * 0.5, 0)
        let offsetY = max((readable.height - scrollView.contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: scrollView.contentSize.width * 0.5 + offsetX,
            y: scrollView.contentSize.height * 0.5 + offsetY
        )
    }
}
