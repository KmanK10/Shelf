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
        page.onVisualPageSwipe = { [weak self] swipeLeft in
            self?.turnPage(from: index, swipeLeft: swipeLeft)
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
    /// `true` means the finger moved left (next page in LTR).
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
    private var displaySize: CGSize = .zero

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
        // Image is sized to the current fit at zoomScale 1; pinch zooms from there.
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
        guard size != laidOutSize || pendingFitReset else { return }
        laidOutSize = size
        // Never clear a manual pinch just because layout ran (e.g. chrome toggle).
        layoutImage(resetZoom: pendingFitReset)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        isZooming = true
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateContentInsets()
        let zoomed = scrollView.zoomScale > 1.04
        userZoomed = zoomed
        updatePanMode()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isZooming = false
        let nearFit = scale <= 1.08
        userZoomed = !nearFit
        if nearFit {
            scrollView.setZoomScale(1, animated: true)
            userZoomed = false
        }
        updateContentInsets()
        updatePanMode()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let absVelocity = abs(velocity.x)
        guard absVelocity > 0.2 else { return }

        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let maxX = max(scrollView.contentSize.width - scrollView.bounds.width + inset.right, minX)
        let atLeft = scrollView.contentOffset.x <= minX + 2
        let atRight = scrollView.contentOffset.x >= maxX - 2
        let overflowsHorizontally = scrollView.contentSize.width > scrollView.bounds.width + 1
        let browsingFitOverflow = overflowsHorizontally && scrollView.zoomScale <= 1.08 && !userZoomed

        // Fit height (and any overflow at default zoom): fast swipe turns the page,
        // slower drag pans the artwork.
        if browsingFitOverflow {
            if absVelocity >= 1.05 {
                targetContentOffset.pointee = scrollView.contentOffset
                onVisualPageSwipe?(velocity.x < 0)
            }
            return
        }

        // Manually zoomed: allow a page turn once the finger reaches the edge.
        if userZoomed || scrollView.zoomScale > 1.04 {
            if velocity.x < -0.35 && atRight {
                targetContentOffset.pointee = scrollView.contentOffset
                onVisualPageSwipe?(true)
            } else if velocity.x > 0.35 && atLeft {
                targetContentOffset.pointee = scrollView.contentOffset
                onVisualPageSwipe?(false)
            }
        }
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if userZoomed || scrollView.zoomScale > 1.08 {
            userZoomed = false
            scrollView.setZoomScale(1, animated: true)
            updatePanMode()
            return
        }
        userZoomed = true
        updatePanMode()
        let point = recognizer.location(in: imageView)
        let target: CGFloat = 2.5
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
    }

    private func pointSize(for image: UIImage) -> CGSize {
        CGSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
    }

    /// Scale that maps the image into the scroll view for the current fit mode.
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

    /// Sizes the image to the chosen fit at zoomScale 1 so Fit controls never
    /// leave a vanishing/tiny zoom on a full-resolution frame.
    private func layoutImage(resetZoom: Bool) {
        guard let image = imageView.image else { return }
        let bounds = scrollView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else {
            pendingFitReset = true
            return
        }

        let imageSize = pointSize(for: image)
        let scale = fitScale(for: imageSize, bounds: bounds)
        guard scale.isFinite, scale > 0 else {
            pendingFitReset = true
            return
        }

        displaySize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let shouldReset = resetZoom || pendingFitReset || !userZoomed

        // Reset zoom before changing the zoomable view’s frame.
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        if shouldReset {
            userZoomed = false
            scrollView.zoomScale = 1
        }

        // Keep the image at the content origin and center with insets. Moving
        // imageView.center caused the first pinch to "fill" letterbox margins.
        imageView.frame = CGRect(origin: .zero, size: displaySize)
        scrollView.contentSize = displaySize
        if shouldReset || scrollView.zoomScale < 1 {
            scrollView.zoomScale = 1
        }
        pendingFitReset = false
        updateContentInsets()
        updatePanMode()
    }

    private func updateContentInsets() {
        let bounds = scrollView.bounds.size
        let width = scrollView.contentSize.width
        let height = scrollView.contentSize.height
        let insetX = max((bounds.width - width) * 0.5, 0)
        let insetY = max((bounds.height - height) * 0.5, 0)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
    }

    /// Prefer page-controller swipes only when the page fully fits. Otherwise the
    /// scroll view owns pans (Fit height overflow or a manual pinch), and page
    /// turns come from velocity / edge gestures.
    private func updatePanMode() {
        let overflowsX = scrollView.contentSize.width > scrollView.bounds.width + 1
        let overflowsY = scrollView.contentSize.height > scrollView.bounds.height + 1
        let zoomed = userZoomed || scrollView.zoomScale > 1.04
        let exclusivePan = zoomed || overflowsX || (fit == .width && overflowsY)

        scrollView.isScrollEnabled = exclusivePan
        scrollView.isDirectionalLockEnabled = exclusivePan
        onNeedsExclusivePan?(exclusivePan)
    }

    private func applyBackground() {
        let color: UIColor = usesDarkPage ? UIColor(white: 0.07, alpha: 1) : UIColor(white: 0.94, alpha: 1)
        view.backgroundColor = color
        scrollView.backgroundColor = color
        spinner.color = usesDarkPage ? .white : .darkGray
    }
}
