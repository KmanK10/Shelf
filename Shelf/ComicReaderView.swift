import SwiftUI
import UIKit
import ShelfCore

struct ComicReaderView: View {
    var launch: ReaderLaunch
    var startPage: Int
    var onAdvance: (ReaderLaunch) -> Void

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var currentPage: Int
    @State private var showsChrome = true
    @State private var saveTask: Task<Void, Never>?
    @State private var didChangePage = false
    @State private var fit = PageFit.page
    @State private var fitToken = 0
    @State private var textZoom = 1.0

    private var usesDarkPage: Bool {
        switch model.appearance {
        case .light: return false
        case .dark: return true
        case .system: return colorScheme == .dark
        }
    }

    private var pageBackground: Color {
        usesDarkPage ? Color(white: 0.07) : Color(white: 0.94)
    }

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
            // Full-bleed under the notch/chrome. Zoom is only reset by Fit buttons
            // (fitToken), not by showing or hiding the menu.
            ComicPageControllerRepresentable(
                pageCount: max(launch.pageCount, 1),
                pageIndex: currentPage,
                fit: fit,
                fitToken: fitToken,
                rightToLeft: model.readingDirection == .rightToLeft,
                usesDarkPage: usesDarkPage,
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
            .ignoresSafeArea()
            .id("\(model.readingDirection)-\(usesDarkPage)")
        }
        .background(pageBackground.ignoresSafeArea())
        .statusBarHidden(!showsChrome)
        .onChange(of: currentPage) { _, _ in
            didChangePage = true
            scheduleSave()
            prefetchAroundCurrentPage()
        }
        .onAppear {
            prefetchAroundCurrentPage()
        }
        .onDisappear {
            saveTask?.cancel()
            Task { await save(keepScroll: false) }
        }
    }

    private func prefetchAroundCurrentPage() {
        model.prefetchPageImages(
            chapterId: launch.chapterId,
            around: currentPage,
            pageCount: max(launch.pageCount, 1),
            localPageURLs: launch.localPageURLs,
            radius: 4
        )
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
    var usesDarkPage: Bool
    var loadImage: (Int) async -> UIImage?
    var onPageChange: (Int) -> Void
    var onToggleChrome: () -> Void

    func makeUIViewController(context: Context) -> ComicReaderController {
        let controller = ComicReaderController(pageCount: pageCount, startPage: pageIndex, rightToLeft: rightToLeft)
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        controller.fit = fit
        controller.usesDarkPage = usesDarkPage
        context.coordinator.fitToken = fitToken
        return controller
    }

    func updateUIViewController(_ controller: ComicReaderController, context: Context) {
        controller.loadImage = loadImage
        controller.onPageChange = onPageChange
        controller.onToggleChrome = onToggleChrome
        controller.usesDarkPage = usesDarkPage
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
    var usesDarkPage = true {
        didSet { applyBackground() }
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
        applyBackground()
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
        if completed {
            for case let page as ZoomPageController in previousViewControllers {
                page.resetToFitZoom(animated: false)
            }
        }
        guard completed, let page = pageViewController.viewControllers?.first as? ZoomPageController else { return }
        onPageChange?(page.index)
    }

    func resetFit(_ fit: PageFit) {
        self.fit = fit
        for case let page as ZoomPageController in pageViewController.viewControllers ?? [] {
            page.apply(fit: fit, resetZoom: true)
        }
        // Do not force paging on — Fit width/height need exclusive pan, including in landscape.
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

    private func applyBackground() {
        let color: UIColor = usesDarkPage ? UIColor(white: 0.07, alpha: 1) : UIColor(white: 0.94, alpha: 1)
        view.backgroundColor = color
        pageViewController.view.backgroundColor = color
        for case let page as ZoomPageController in pageViewController.viewControllers ?? [] {
            page.usesDarkPage = usesDarkPage
        }
    }

    private func makePage(_ index: Int) -> ZoomPageController {
        let page = ZoomPageController(index: index)
        page.fit = fit
        page.usesDarkPage = usesDarkPage
        page.loadImage = { [weak self] in
            await self?.loadImage?(index)
        }
        page.onNeedsExclusivePan = { [weak self] exclusive in
            self?.setPagingEnabled(!exclusive)
        }
        page.onVisualPageSwipe = { [weak self, weak page] swipeLeft in
            guard let self, let page else { return }
            self.turnPage(from: page.index, swipeLeft: swipeLeft)
        }
        page.onSingleTap = { [weak self] in
            self?.onToggleChrome?()
        }
        return page
    }

    private func turnPage(from index: Int, swipeLeft: Bool) {
        let delta = rightToLeft ? (swipeLeft ? -1 : 1) : (swipeLeft ? 1 : -1)
        let next = index + delta
        guard next >= 0, next < pageCount else { return }
        let direction: UIPageViewController.NavigationDirection = delta > 0 ? .forward : .reverse
        let page = makePage(next)
        pageViewController.setViewControllers([page], direction: direction, animated: true)
        onPageChange?(next)
    }
}

final class ZoomPageController: UIViewController, UIScrollViewDelegate {
    let index: Int
    var fit: PageFit = .page
    var loadImage: (() async -> UIImage?)?
    /// When true, the page view controller should not steal horizontal pans.
    var onNeedsExclusivePan: ((Bool) -> Void)?
    /// `true` means the finger flicked left (next page in LTR).
    var onVisualPageSwipe: ((Bool) -> Void)?
    var onSingleTap: (() -> Void)?
    var usesDarkPage = true {
        didSet { applyBackground() }
    }

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var userZoomed = false
    private var isZooming = false
    private var laidOutSize: CGSize = .zero
    private var pendingFitReset = false
    /// Zoom scale that applies the current Fit mode to the full-resolution image.
    private var fitZoomScale: CGFloat = 1

    init(index: Int) {
        self.index = index
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyBackground()
        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        imageView.contentMode = .scaleToFill
        view.addSubview(scrollView)
        scrollView.addSubview(imageView)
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
        applyBackground()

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
            pendingFitReset = true
            laidOutSize = .zero
            layoutImage(resetZoom: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Don't keep a pinch level when this page leaves the screen.
        resetToFitZoom(animated: false)
    }

    func apply(fit: PageFit, resetZoom: Bool) {
        self.fit = fit
        if resetZoom {
            userZoomed = false
            pendingFitReset = true
        }
        layoutImage(resetZoom: resetZoom || !userZoomed)
    }

    func resetToFitZoom(animated: Bool) {
        guard fitZoomScale > 0 else { return }
        userZoomed = false
        if animated {
            scrollView.setZoomScale(fitZoomScale, animated: true)
        } else {
            scrollView.zoomScale = fitZoomScale
        }
        updateInsets()
        updatePanMode()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 1, size.height > 1, !isZooming else { return }
        guard size != laidOutSize || pendingFitReset else { return }
        laidOutSize = size
        layoutImage(resetZoom: pendingFitReset)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        isZooming = true
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateInsets()
        userZoomed = scrollView.zoomScale > fitZoomScale * 1.02
        updatePanMode()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isZooming = false
        if scale <= fitZoomScale * 1.02 {
            scrollView.setZoomScale(fitZoomScale, animated: true)
            userZoomed = false
        } else {
            userZoomed = true
        }
        updateInsets()
        updatePanMode()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        if handlePageTurnIfNeeded(scrollView: scrollView, velocity: velocity) {
            targetContentOffset.pointee = scrollView.contentOffset
        }
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil, fitZoomScale > 0 else { return }
        if userZoomed || scrollView.zoomScale > fitZoomScale * 1.05 {
            resetToFitZoom(animated: true)
            return
        }
        userZoomed = true
        updatePanMode()
        let point = recognizer.location(in: imageView)
        let target = fitZoomScale * 2.5
        let size = CGSize(
            width: scrollView.bounds.width / target,
            height: scrollView.bounds.height / target
        )
        let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
    }

    /// Page turns only at content edges (or when there is no room to pan on that axis).
    @discardableResult
    private func handlePageTurnIfNeeded(scrollView: UIScrollView, velocity: CGPoint) -> Bool {
        guard scrollView.isScrollEnabled else { return false }
        let absVelocity = abs(velocity.x)
        guard absVelocity > 0.35 else { return false }

        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let maxX = max(scrollView.contentSize.width - scrollView.bounds.width + inset.right, minX)
        let atLeft = scrollView.contentOffset.x <= minX + 3
        let atRight = scrollView.contentOffset.x >= maxX - 3
        let canPanX = scrollView.contentSize.width > scrollView.bounds.width + 1
        // Positive velocity.x → content offset increasing → finger flicked left.
        let fingerFlickedLeft = velocity.x > 0

        if !canPanX {
            // Fit width (and similar): no horizontal pan room, so a flick turns the page.
            if absVelocity >= 0.5 {
                onVisualPageSwipe?(fingerFlickedLeft)
                return true
            }
            return false
        }

        // Fit height / zoomed: pan freely; only turn once you hit the edge.
        if fingerFlickedLeft && atRight {
            onVisualPageSwipe?(true)
            return true
        }
        if !fingerFlickedLeft && atLeft {
            onVisualPageSwipe?(false)
            return true
        }
        return false
    }

    private func pointSize(for image: UIImage) -> CGSize {
        CGSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
    }

    private func fitScale(for imageSize: CGSize, bounds: CGSize) -> CGFloat {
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

    /// Full-resolution image with `minimumZoomScale` = fit. Pinch zooms the page
    /// itself (Photos-style) with no letterbox snap, and pan stays on the artwork.
    private func layoutImage(resetZoom: Bool) {
        guard let image = imageView.image else { return }
        let bounds = scrollView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else {
            pendingFitReset = true
            return
        }

        let imageSize = pointSize(for: image)
        let fit = fitScale(for: imageSize, bounds: bounds)
        guard fit.isFinite, fit > 0 else {
            pendingFitReset = true
            return
        }

        let shouldReset = resetZoom || pendingFitReset || !userZoomed
        fitZoomScale = fit
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = max(fit * 5, fit + 0.01)

        imageView.frame = CGRect(origin: .zero, size: imageSize)
        scrollView.contentSize = imageSize

        if shouldReset {
            userZoomed = false
            scrollView.zoomScale = fit
        } else {
            let clamped = min(max(scrollView.zoomScale, fit), scrollView.maximumZoomScale)
            scrollView.zoomScale = clamped
            userZoomed = clamped > fit * 1.02
        }

        pendingFitReset = false
        updateInsets()
        updatePanMode()
    }

    private func updateInsets() {
        let bounds = scrollView.bounds.size
        let width = scrollView.contentSize.width
        let height = scrollView.contentSize.height
        let insetX = max((bounds.width - width) * 0.5, 0)
        let insetY = max((bounds.height - height) * 0.5, 0)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
    }

    private func updatePanMode() {
        let overflowsX = scrollView.contentSize.width > scrollView.bounds.width + 1
        let overflowsY = scrollView.contentSize.height > scrollView.bounds.height + 1
        let zoomed = userZoomed || scrollView.zoomScale > fitZoomScale * 1.02
        // Fit width/height need the scroll view (and edge page-turns) in every orientation.
        let exclusivePan = zoomed || overflowsX || overflowsY || fit == .width || fit == .height
        scrollView.isScrollEnabled = exclusivePan
        scrollView.isDirectionalLockEnabled = true
        onNeedsExclusivePan?(exclusivePan)
    }

    private func applyBackground() {
        let color: UIColor = usesDarkPage ? UIColor(white: 0.07, alpha: 1) : UIColor(white: 0.94, alpha: 1)
        view.backgroundColor = color
        scrollView.backgroundColor = color
        spinner.color = usesDarkPage ? .white : .darkGray
    }
}
