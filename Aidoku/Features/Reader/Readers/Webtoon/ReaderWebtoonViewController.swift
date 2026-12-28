//
//  ReaderWebtoonViewController.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 9/27/22.
//

import AidokuRunner
import AsyncDisplayKit
import UIKit

class ReaderWebtoonViewController: ZoomableCollectionViewController {
    let viewModel: ReaderWebtoonViewModel
    let chapterCache: ReaderChapterCache
    let chapterLoader: ReaderChapterLoader
    weak var delegate: ReaderHoldingDelegate?

    var chapter: AidokuRunner.Chapter?
    var readingMode: ReadingMode = .webtoon {
        didSet {
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
            layout?.spacing = readingMode == .webtoon ? 0 : 15
            collectionNode.invalidateCalculatedLayout()
        }
    }

    private let pillarboxLayoutState = ReaderPillarboxLayoutState()

    // Indicates if infinite scroll is enabled
    private lazy var infinite = UserDefaults.standard.bool(forKey: "Reader.verticalInfiniteScroll")
    // How many pages before the end of the last chapter the next one starts loading
    private lazy var pagesToPreload = UserDefaults.standard.integer(forKey: "Reader.pagesToPreload")
    // How many chapters we allow to be held in memory
    private let maxRetainedChapters = 3
    private var loadingPrevious = false
    private var loadingNext = false
    private var isTrimmingChapters = false
    private var chapterLoadTask: Task<Void, Never>?

    // The chapters currently shown in the reader view
    var chapters: [AidokuRunner.Chapter] = []
    // The pages corresponding to the `chapters` variable
    var pages: [[Page]] = []
    /// Set after a chapter switch during one drag/fling, so a single
    /// swipe can move at most one chapter (see scrollViewDidScroll).
    /// Reset when a new drag starts and when scrolling settles.
    private var didMoveChapterDuringCurrentScroll = false
    private var dictionaryOverlayTapHandler: ((String, String, CGRect, [CGRect]) -> Void)?
    private var dictionaryOverlayInteractionMode: DictionaryOverlayInteractionMode = .none

    // Indicates if the page slider is currently in use
    private var isSliding = false
    // Indicates if a zoom gesture is in progress
    var isZooming = false
    // Indicates if a scroll is in progress
    private var isScrolling = false
    // Indicates if an info refresh should be done if info pages are off screen
    private var needsInfoRefresh = false
    // How many size transitions haven't completed yet, so overlapping ones share the first anchor
    private var pendingSizeTransitions = 0
    private(set) var isContentScrolling = false {
        didSet {
            guard isContentScrolling != oldValue else { return }
            onContentScrollingChange?(isContentScrolling)
        }
    }

    // Stores the last calculated page number
    private var previousPage = 0
    private var lastPreloadCheckOffsetY: CGFloat = -.greatestFiniteMagnitude
    private var scrubSettledOffsetY: CGFloat?
    private var scrubSettledUntil: CFTimeInterval = 0
    private var lastScrubFocusPage: Int?

    private var autoScrollDisplayLink: CADisplayLink?
    private var autoScrollLastTimestamp: CFTimeInterval?
    private var autoScrollPausedForUserInteraction = false

    private var verticalScrollMode: ReaderSettings.VerticalScrollMode = AppSettings.reader.verticalScrollMode.get()
    private var dragStartContentOffsetY: CGFloat = 0
    private var defaultPreloadTuning: ASRangeTuningParameters?

    var screenshotCaptureSession: WebtoonScreenshotCaptureSession?
    var onScreenshotCaptureProgress: ((Int, Int) -> Void)?
    var isCapturingScreenshot: Bool {
        screenshotCaptureSession != nil
    }

    var isActivelyScrolling: Bool {
        isContentScrolling
    }

    var isUserScrubbing: Bool {
        isSliding
    }

    func setHorizontalScrubLocked(_ locked: Bool) {
        if locked {
            // Stop any active vertical drag/deceleration cleanly so releasing
            // horizontal scrub never inherits residual vertical velocity or snaps back.
            let currentOffset = scrollView.contentOffset
            scrollView.panGestureRecognizer.isEnabled = false
            scrollView.panGestureRecognizer.isEnabled = true
            scrollView.setContentOffset(currentOffset, animated: false)
            collectionNode.contentOffset = currentOffset
        }
        scrollView.isScrollEnabled = !locked
    }

    func handlePreviousChapterCacheCleanedUp() {
        trimDistantChapters()
    }

    private(set) var isAutoScrolling = false {
        didSet {
            guard isAutoScrolling != oldValue else { return }
            onAutoScrollStateChange?(isAutoScrolling)
        }
    }
    var onAutoScrollStateChange: ((Bool) -> Void)?
    var onContentScrollingChange: ((Bool) -> Void)?

    init(
        source: AidokuRunner.Source?,
        manga: AidokuRunner.Manga,
        temporaryPageStore: ReaderTemporaryPageStore,
        chapterCache: ReaderChapterCache,
        chapterLoader: ReaderChapterLoader
    ) {
        self.chapterCache = chapterCache
        self.chapterLoader = chapterLoader
        self.viewModel = ReaderWebtoonViewModel(
            source: source,
            manga: manga,
            temporaryPageStore: temporaryPageStore
        )
        super.init(layout: VerticalContentOffsetPreservingLayout())
    }

    deinit {
        chapterLoadTask?.cancel()
        autoScrollDisplayLink?.invalidate()
    }

    override func configure() {
        super.configure()

        collectionNode.delegate = self
        collectionNode.dataSource = self
//        collectionNode.view.prefetchDataSource = self
//        collectionNode.isPrefetchingEnabled = true

        // Keep display & preload buffers balanced so scrolling stays smooth without
        // retaining excessive offscreen bitmaps or ignoring iOS low-memory pressure.
        let fullDisplay = ASRangeTuningParameters(leadingBufferScreenfuls: 1, trailingBufferScreenfuls: 0.5)
        let minimumDisplay = ASRangeTuningParameters(leadingBufferScreenfuls: 1, trailingBufferScreenfuls: 0.5)
        let lowMemoryDisplay = ASRangeTuningParameters(leadingBufferScreenfuls: 0.5, trailingBufferScreenfuls: 0.25)

        let fullPreload = ASRangeTuningParameters(leadingBufferScreenfuls: 2, trailingBufferScreenfuls: 0.75)
        let minimumPreload = ASRangeTuningParameters(leadingBufferScreenfuls: 1.5, trailingBufferScreenfuls: 0.5)
        let lowMemoryPreload = ASRangeTuningParameters(leadingBufferScreenfuls: 1, trailingBufferScreenfuls: 0.25)

        defaultPreloadTuning = fullPreload
        collectionNode.setTuningParameters(fullDisplay, for: .full, rangeType: .display)
        collectionNode.setTuningParameters(minimumDisplay, for: .minimum, rangeType: .display)
        collectionNode.setTuningParameters(lowMemoryDisplay, for: .lowMemory, rangeType: .display)
        collectionNode.setTuningParameters(fullPreload, for: .full, rangeType: .preload)
        collectionNode.setTuningParameters(minimumPreload, for: .minimum, rangeType: .preload)
        collectionNode.setTuningParameters(lowMemoryPreload, for: .lowMemory, rangeType: .preload)

        scrollView.contentInset = .zero
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bounces = false // bouncing can cause issues with page appending
        scrollView.scrollsToTop = false // dont want status bar tap to work
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(handleAutoScrollPan(_:)))
        scrollNode.insetsLayoutMarginsFromSafeArea = false
        applyVerticalScrollMode()

        if #available(iOS 27.0, *) {
            scrollView.topEdgeEffect.style = .soft
            scrollView.bottomEdgeEffect.style = .soft
            collectionNode.view.topEdgeEffect.isHidden = true
            collectionNode.view.bottomEdgeEffect.isHidden = true
        }

        collectionNode.contentInset = .zero
        collectionNode.showsVerticalScrollIndicator = false
        collectionNode.showsHorizontalScrollIndicator = false
        collectionNode.view.contentInsetAdjustmentBehavior = .never
        collectionNode.view.bounces = false
        collectionNode.view.scrollsToTop = false

        collectionNode.automaticallyManagesSubnodes = true
        collectionNode.shouldAnimateSizeChanges = false
        collectionNode.insetsLayoutMarginsFromSafeArea = false

        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        updateDoubleTapZoomSetting()

        zoomView.onZoomScaleChanged = { [weak self] scale in
            self?.setLiveTextButtonHidden(scale != 1)
        }

        // set initial portrait state before view presentation
        let isPortrait = view.bounds.size.height >= view.bounds.size.width
        pillarboxLayoutState.setIsPortrait(isPortrait)
    }

    override func observe() {
        addObserver(forName: "Reader.verticalInfiniteScroll") { [weak self] notification in
            self?.infinite = notification.object as? Bool ?? UserDefaults.standard.bool(forKey: "Reader.verticalInfiniteScroll")
        }
        for key in [
            "Reader.disableDoubleTap",
            AppSettings.dictionary.enable.key,
            AppSettings.dictionary.lookupGesture.key,
            AppSettings.dictionary.restrictOCRLanguages.key,
            AppSettings.dictionary.restrictedOCRLanguages.key
        ] {
            addObserver(forName: key) { [weak self] _ in
                self?.updateDoubleTapZoomSetting()
            }
        }
        addObserver(forName: "Reader.pagesToPreload") { [weak self] notification in
            self?.pagesToPreload = notification.object as? Int
                ?? UserDefaults.standard.integer(forKey: "Reader.pagesToPreload")
        }
        addObserver(forName: AppSettings.reader.verticalScrollMode.key) { [weak self] _ in
            self?.verticalScrollMode = AppSettings.reader.verticalScrollMode.get()
            self?.applyVerticalScrollMode()
        }
        addObserver(forName: .readerShowingBars) { [weak self] _ in
            self?.setLiveTextButtonHidden(false)
        }
        addObserver(forName: .readerHidingBars) { [weak self] _ in
            self?.setLiveTextButtonHidden(true)
        }

        addObserver(forName: UIApplication.didReceiveMemoryWarningNotification.rawValue) { [weak self] _ in
            LogManager.logger.warn("Received memory warning in webtoon reader")

            self?.chapterCache.clearMemoryCache()
            if let loader = self?.chapterLoader {
                Task {
                    await loader.pauseBackgroundPreload(seconds: 6)
                }
            }
            // drop chapters far from the current one; their pages are
            // reloaded from the disk cache / source if the user goes back
            self?.trimDistantChapters(force: true)
        }
    }

    enum ScreenPosition {
        case top
        case middle
        case bottom
    }

    /// Get the current row of the page view at `pos`
    func getCurrentPagePath(pos: ScreenPosition = .middle) -> IndexPath? {
        let additional: CGFloat
        switch pos {
            case .top: additional = 0
            case .middle: additional = collectionNode.bounds.height / 2
            case .bottom: additional = collectionNode.bounds.height
        }
        let currentPoint = CGPoint(x: collectionNode.contentOffset.x, y: collectionNode.contentOffset.y + additional)
        return collectionNode.indexPathForItem(at: currentPoint)
    }

    func getCurrentPage() -> Int {
        guard
            let chapter = chapter,
            let chapterIndex = chapters.firstIndex(of: chapter)
        else { return 0 }
        return pageNumber(for: getCurrentPagePath(), chapterIndex: chapterIndex)
    }

    private func pageNumber(for pagePath: IndexPath?, chapterIndex: Int) -> Int {
        guard let currentPages = pages[safe: chapterIndex] else { return 0 }
        let pageRow = pagePath?.row ?? 0
        let hasStartInfo = currentPages.first?.type != .imagePage
        return min(
            max(pageRow + (hasStartInfo ? 0 : 1), 0),
            currentPages.count - (hasStartInfo ? 1 : 0)
        )
    }

    /// Put the collection node back into the full preload range.
    private func restorePreloadRange() {
        (collectionNode as ASRangeControllerUpdateRangeProtocol).updateCurrentRange(with: .full)
    }

    private func canTrimSection(at index: Int) -> Bool {
        guard
            !isCapturingScreenshot,
            chapters.count > maxRetainedChapters,
            pages.indices.contains(index),
            chapters.indices.contains(index),
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
        else { return false }
        if let chapter, chapters.firstIndex(of: chapter) == index { return false }

        // A section two or more chapters away from the current one cannot
        // be on screen: the current chapter and its immediate neighbours
        // sit between it and the viewport. Trim it even when its layout
        // has not been calculated yet (zero-height attributes), otherwise
        // a missed trim is never retried and sections pile up chapter
        // after chapter, which is what made long sessions lag and crash.
        if let currentIndex = chapter.flatMap({ chapters.firstIndex(of: $0) }), abs(index - currentIndex) >= 2 {
            return true
        }

        // test the section's frame against the viewport rather than sampling index paths
        guard
            !pages[index].isEmpty,
            let firstFrame = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: index))?.frame,
            let lastFrame = layout.layoutAttributesForItem(at: IndexPath(item: pages[index].count - 1, section: index))?.frame,
            firstFrame.height > 0,
            lastFrame.height > 0
        else { return false }
        let visible = CGRect(origin: collectionNode.contentOffset, size: collectionNode.bounds.size)
        return lastFrame.maxY <= visible.minY || firstFrame.minY >= visible.maxY
    }

    /// Drop all chapters farthest from the current one when more than
    /// `maxRetainedChapters` are held. Loops until within the cap so long
    /// continuous reading / auto-scroll sessions never accumulate unbounded sections.
    private func trimDistantChapters(force: Bool = false) {
        guard
            !isTrimmingChapters,
            chapters.count > maxRetainedChapters,
            let chapter,
            chapters.firstIndex(of: chapter) != nil,
            !isZooming,
            (force || !isScrolling || chapters.count > maxRetainedChapters + 1)
        else { return }

        isTrimmingChapters = true
        Task { @MainActor [weak self] in
            defer { self?.isTrimmingChapters = false }
            while let self, !self.isZooming, self.chapters.count > self.maxRetainedChapters {
                guard
                    let currentChapter = self.chapter,
                    let currentIndex = self.chapters.firstIndex(of: currentChapter)
                else { break }

                let trimIndex: Int
                if currentIndex >= 2 {
                    trimIndex = 0
                } else if self.chapters.count - 1 - currentIndex >= 2 {
                    trimIndex = self.chapters.count - 1
                } else {
                    break
                }
                guard self.canTrimSection(at: trimIndex) else { break }

                if trimIndex < currentIndex {
                    let layout = self.collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
                    layout?.preserveOffsetAcrossChangeAbove()
                }
                self.chapters.remove(at: trimIndex)
                self.pages.remove(at: trimIndex)
                await self.collectionNode.performBatch(animated: false) {
                    self.collectionNode.deleteSections(IndexSet(integer: trimIndex))
                }
                self.scrollView.contentOffset = self.collectionNode.contentOffset
                self.zoomView.adjustContentSize()
            }
        }
    }

    private func setLiveTextButtonHidden(_ hidden: Bool) {
        collectionNode.visibleNodes.forEach {
            guard let pageNode = $0 as? ReaderWebtoonPageNode else { return }
            if hidden || delegate?.barsHidden == true {
                pageNode.setLiveTextHidden(true)
            } else {
                let scale = zoomView.scrollNode.view.zoomScale
                pageNode.setLiveTextHidden(scale != 1)
            }
        }
    }

    private func updateDoubleTapZoomSetting() {
        let language = chapter?.language ?? viewModel.source?.languages.first
        zoomView.doubleTapEnabled = !AppSettings.dictionary.isReaderDoubleTapDisabled(language: language)
    }

    private func applyVerticalScrollMode() {
        scrollView.decelerationRate = verticalScrollMode.decelerationRate
        let minimumPreload = ASRangeTuningParameters(leadingBufferScreenfuls: 1.5, trailingBufferScreenfuls: 0.5)
        let lowMemoryPreload = ASRangeTuningParameters(leadingBufferScreenfuls: 1, trailingBufferScreenfuls: 0.25)
        switch verticalScrollMode {
            case .standard, .snappyPaging:
                if let defaultPreloadTuning {
                    collectionNode.setTuningParameters(defaultPreloadTuning, for: .full, rangeType: .preload)
                    collectionNode.setTuningParameters(minimumPreload, for: .minimum, rangeType: .preload)
                    collectionNode.setTuningParameters(lowMemoryPreload, for: .lowMemory, rangeType: .preload)
                }
            case .smoothCoasting:
                let expanded = ASRangeTuningParameters(leadingBufferScreenfuls: 2.5, trailingBufferScreenfuls: 1)
                collectionNode.setTuningParameters(expanded, for: .full, rangeType: .preload)
                collectionNode.setTuningParameters(minimumPreload, for: .minimum, rangeType: .preload)
                collectionNode.setTuningParameters(lowMemoryPreload, for: .lowMemory, rangeType: .preload)
        }
    }
}

// MARK: - Auto Scroll
extension ReaderWebtoonViewController {
    func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
        } else {
            startAutoScroll()
        }
    }

    func stopAutoScroll() {
        isAutoScrolling = false
        autoScrollPausedForUserInteraction = false
        autoScrollLastTimestamp = nil
        autoScrollDisplayLink?.invalidate()
        autoScrollDisplayLink = nil

        updateContentScrollingState()
    }

    private func startAutoScroll() {
        guard !isAutoScrolling else { return }

        isAutoScrolling = true
        resumeAutoScroll()

        let displayLink = CADisplayLink(target: self, selector: #selector(handleAutoScrollFrame(_:)))
        displayLink.add(to: .main, forMode: .common)
        autoScrollDisplayLink = displayLink

        updateContentScrollingState()
    }

    func pauseAutoScroll() {
        guard isAutoScrolling else { return }
        autoScrollPausedForUserInteraction = true
        autoScrollLastTimestamp = nil
        updateContentScrollingState()
    }

    func resumeAutoScroll() {
        guard isAutoScrolling else { return }
        autoScrollPausedForUserInteraction = false
        autoScrollLastTimestamp = nil
        updateContentScrollingState()
    }

    @objc private func handleAutoScrollPan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .began else { return }
        pauseAutoScroll()
    }

    @objc private func handleAutoScrollFrame(_ displayLink: CADisplayLink) {
        defer { autoScrollLastTimestamp = displayLink.timestamp }

        guard
            isAutoScrolling,
            !autoScrollPausedForUserInteraction,
            !isZooming,
            !isSliding,
            let previousTimestamp = autoScrollLastTimestamp
        else {
            return
        }

        restorePreloadRange()

        let speed = max(UserDefaults.standard.integer(forKey: "Reader.autoScrollSpeed"), 1)
        let distance = CGFloat(speed * 100) * CGFloat(displayLink.timestamp - previousTimestamp)
        let minimumY = -scrollView.adjustedContentInset.top
        let maximumY = max(
            minimumY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let nextY = min(max(scrollView.contentOffset.y + distance, minimumY), maximumY)

        scrollView.setContentOffset(.init(x: scrollView.contentOffset.x, y: nextY), animated: false)

        if nextY >= maximumY {
            stopAutoScroll()

            if infinite {
                isScrolling = false
                checkInfiniteLoad()
            }
        }
    }

    private func updateContentScrollingState() {
        isContentScrolling =
            scrollView.isDragging
            || scrollView.isDecelerating
            || (isAutoScrolling && !autoScrollPausedForUserInteraction)
    }
}

// MARK: - Scroll View Delegate
extension ReaderWebtoonViewController {
    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        scrubSettledOffsetY = nil
        scrubSettledUntil = 0
        dragStartContentOffsetY = scrollView.contentOffset.y
        // A new drag may move to the next/previous chapter once.
        didMoveChapterDuringCurrentScroll = false
        restorePreloadRange()
        pauseAutoScroll()
        setLiveTextButtonHidden(true)
        updateContentScrollingState()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard !isZooming, !isSliding, !isAutoScrolling else { return }
        verticalScrollMode.adjustTargetContentOffset(
            targetContentOffset,
            in: scrollView,
            velocity: velocity,
            dragStartY: dragStartContentOffsetY,
            viewportHeight: collectionNode.bounds.height
        )
    }

    // Update current page when scrolling
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        super.scrollViewDidScroll(scrollView)

        isScrolling = true

        // ignore if page slider is being used
        guard !isSliding && !isZooming else { return }

        guard
            let chapter = chapter,
            let chapterIndex = chapters.firstIndex(of: chapter)
        else { return }

        let pagePath = getCurrentPagePath()
        let pageSection = pagePath?.section ?? 0

        if infinite {
            // The middle of the screen is inside the current chapter, so
            // the user is actually reading it: a later crossing is a
            // fresh, intentional chapter switch. This also re-arms the
            // switch for auto-scroll, which never starts a new drag.
            if pageSection == chapterIndex {
                didMoveChapterDuringCurrentScroll = false
            }
        }

        if infinite, !didMoveChapterDuringCurrentScroll {
            // check if we need to switch chapters. Only one switch per
            // drag/fling: without this, a fast fling from the end of one
            // chapter crosses the next chapter's whole section in a few
            // scroll events and lands two chapters ahead (e.g. 5 -> 7),
            // skipping the chapter in between. Weak networks make it
            // worse, because failed pages keep their placeholder height
            // and the layout jumps as images load in.
            let chapterBeforeMove = chapter
            if chapterIndex > 0 && pageSection < chapterIndex {
                movePreviousChapter()
            } else if chapterIndex < chapters.count - 1 {
                if pageSection > chapterIndex {
                    moveNextChapter()
                }
            }
            if self.chapter != chapterBeforeMove {
                didMoveChapterDuringCurrentScroll = true
                needsInfoRefresh = true
            }
        }

        // update page number reusing the already-queried pagePath
        let activeChapterIndex = self.chapter.flatMap { chapters.firstIndex(of: $0) } ?? chapterIndex
        let page = pageNumber(for: pagePath, chapterIndex: activeChapterIndex)

        var shouldSuppressPageSync = false
        if scrubSettledUntil > 0 {
            if !scrollView.isDragging && !scrollView.isDecelerating && !isAutoScrolling && CACurrentMediaTime() < scrubSettledUntil {
                shouldSuppressPageSync = true
            } else if scrollView.isDragging || scrollView.isDecelerating || isAutoScrolling || CACurrentMediaTime() >= scrubSettledUntil {
                scrubSettledUntil = 0
                scrubSettledOffsetY = nil
            }
        }

        let pageDidChange = !shouldSuppressPageSync && previousPage != page
        if pageDidChange {
            previousPage = page
            delegate?.setCurrentPage(page, position: nil)
            if let activeChapter = self.chapter {
                let focusIndex = max(0, page - 1)
                Task { [chapterLoader] in
                    await chapterLoader.updateFocus(chapterKey: activeChapter.key, pageIndex: focusIndex)
                }
            }
        }

        if isCapturingScreenshot {
            updateLongScreenshotCaptureOnScroll()
        }

        if infinite {
            let offsetY = scrollView.contentOffset.y
            if pageDidChange || abs(offsetY - lastPreloadCheckOffsetY) >= 180 {
                lastPreloadCheckOffsetY = offsetY
                checkNextChapterPreloadIfNeeded()
            }
        }
    }

    // disable slider movement while zooming
    // zooming sometimes causes page count to jitter between two pages
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        isZooming = true
        stopAutoScroll()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isZooming = false
        scrollViewDidScroll(scrollView)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        // Stop active scroll deceleration before capturing the rotation anchor.
        let offset = scrollView.contentOffset
        scrollView.setContentOffset(offset, animated: false)
        collectionNode.contentOffset = offset

        let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
        // a transition that starts before the last one completes would capture an in-between position
        if pendingSizeTransitions == 0 {
            layout?.preserveVisiblePosition()
        }
        pendingSizeTransitions += 1

        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate { [weak self] _ in
            guard let self else { return }

            let isPortrait = size.height >= size.width
            pillarboxLayoutState.setIsPortrait(isPortrait)

            self.collectionNode.invalidateCalculatedLayout()
            self.collectionNode.collectionViewLayout.invalidateLayout()
            self.zoomView.adjustContentSize()
        } completion: { [weak self] _ in
            guard let self else { return }

            // restore the anchor against the final bounds, rather than relying on the collection view
            // to have asked for a target offset (it may not, or may ask before the size settles)
            collectionNode.view.layoutIfNeeded()
            let offset = layout?.preservedContentOffset() ?? collectionNode.contentOffset
            pendingSizeTransitions -= 1
            if pendingSizeTransitions == 0 {
                layout?.clearPreservedPosition()
            }
            zoomView.adjustContentSize()
            scrollView.contentOffset = offset
            collectionNode.contentOffset = offset
        }
    }
}

// MARK: - Context Menu
extension ReaderWebtoonViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard
            case let point = interaction.location(in: collectionNode.view),
            let indexPath = collectionNode.indexPathForItem(at: point),
            let node = collectionNode.nodeForItem(at: indexPath) as? ReaderWebtoonPageNode,
            let image = node.imageNode.image,
            !AppSettings.dictionary.isReaderQuickActionsDisabled(language: node.page.language)
        else {
            return nil
        }
        // disable when live text highlighting is active
        if
            #available(iOS 16.0, *),
            let imageAnalaysisInteraction = node.imageNode.imageAnalaysisInteraction,
            imageAnalaysisInteraction.selectableItemsHighlighted
        {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: { [weak self] _ in
            guard let self else { return nil }

            let shareAction = UIAction(
                title: NSLocalizedString("SHARE"),
                image: UIImage(systemName: "square.and.arrow.up")
            ) { _ in
                let items = [image]
                let activityController = UIActivityViewController(activityItems: items, applicationActivities: nil)

                activityController.popoverPresentationController?.sourceView = self.view
                activityController.popoverPresentationController?.sourceRect = CGRect(origin: location, size: .zero)

                self.present(activityController, animated: true)
            }

            let saveToPhotosAction = UIAction(
                title: NSLocalizedString("SAVE_TO_PHOTOS"),
                image: UIImage(systemName: "square.and.arrow.down")
            ) { _ in
                image.saveToAlbum(viewController: self)
            }

            let reloadAction = UIAction(
                title: NSLocalizedString("RELOAD"),
                image: UIImage(systemName: "arrow.clockwise")
            ) { _ in
                Task { @MainActor in
                    await self.reloadPageImage(for: node)
                }
            }

            return UIMenu(title: "", children: [shareAction, saveToPhotosAction, reloadAction])
        })
    }

    /// Reloads the page image for the given webtoon page node
    @MainActor
    private func reloadPageImage(for node: ReaderWebtoonPageNode) async {
        let success = await node.reloadCurrentImage()
        if !success {
            // Show error feedback if reload failed
            showReloadError()
        }
    }

    /// Shows an error message when image reload fails
    private func showReloadError() {
        let alert = UIAlertController(
            title: NSLocalizedString("RELOAD_FAILED"),
            message: NSLocalizedString("RELOAD_FAILED_TEXT"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK"), style: .default))
        present(alert, animated: true)
    }
}

// MARK: - Dictionary Lookup
@available(iOS 18.0, *)
extension ReaderWebtoonViewController: ReaderDictionaryReader {
    func recognizedText(at point: CGPoint) -> TextRecognizer.Result? {
        let collectionPoint = view.convert(point, to: collectionNode.view)
        guard
            let indexPath = collectionNode.indexPathForItem(at: collectionPoint),
            let node = collectionNode.nodeForItem(at: indexPath) as? ReaderWebtoonPageNode,
            let image = node.image,
            let recognizer = node.textRecognizer,
            let imageView = node.imageNode.imageView
        else {
            return nil
        }

        let localPoint = collectionNode.view.convert(collectionPoint, to: imageView)
        guard imageView.bounds.contains(localPoint) else { return nil }

        if var result = recognizer.findText(at: localPoint, in: imageView, imageSize: image.size) {
            result.charRect = imageView.convert(result.charRect, to: view)
            result.charRects = result.charRects.map { imageView.convert($0, to: view) }
            return result
        }
        return nil
    }

    func setDictionaryOverlayTapHandler(_ handler: ((String, String, CGRect, [CGRect]) -> Void)?) {
        dictionaryOverlayTapHandler = handler
    }

    func setDictionaryOverlayInteractionMode(_ mode: DictionaryOverlayInteractionMode) {
        dictionaryOverlayInteractionMode = mode
        for case let cell as ReaderWebtoonPageNode in collectionNode.visibleNodes {
            cell.setDictionaryOverlayInteractionMode(mode)
        }
    }

    func dismissActiveDictionaryOverlay() -> Bool {
        for case let node as ReaderWebtoonPageNode in collectionNode.visibleNodes where node.dismissActiveDictionaryOverlay() {
            return true
        }
        return false
    }

    private func forwardDictionaryOverlayTap(
        text: String,
        contextText: String,
        rect: CGRect,
        charRects: [CGRect],
        from imageView: UIImageView
    ) {
        let rectInView = imageView.convert(rect, to: view)
        let rectsInView = charRects.map { imageView.convert($0, to: view) }
        dictionaryOverlayTapHandler?(text, contextText, rectInView, rectsInView)
    }

    private func bindDictionaryOverlayTap(to cell: ReaderWebtoonPageNode) {
        cell.setDictionaryOverlayInteractionMode(dictionaryOverlayInteractionMode)
        cell.onDictionaryOverlayTap = { [weak self, weak cell] text, contextText, rect, charRects in
            guard let self, let imageView = cell?.imageNode.imageView else { return }
            self.forwardDictionaryOverlayTap(text: text, contextText: contextText, rect: rect, charRects: charRects, from: imageView)
        }
    }
}

// MARK: - Infinite Scroll
extension ReaderWebtoonViewController {

    // check for infinite load when deceleration stops
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if UserDefaults.standard.bool(forKey: "Reader.hideBarsOnSwipe") {
            delegate?.hideBars()
        }

        guard !decelerate else {
            return
        }
        setLiveTextButtonHidden(false)
        // Scrolling settled: the next drag may move chapters again, and
        // any chapters far from the current one can now be trimmed.
        didMoveChapterDuringCurrentScroll = false

        isScrolling = false
        if infinite {
            checkInfiniteLoad()
        }
        trimDistantChapters()
        resumeAutoScroll()
        updateContentScrollingState()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        setLiveTextButtonHidden(false)
        didMoveChapterDuringCurrentScroll = false
        isScrolling = false
        if infinite {
            checkInfiniteLoad()
        }
        trimDistantChapters()
        resumeAutoScroll()
        updateContentScrollingState()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        setLiveTextButtonHidden(false)
        didMoveChapterDuringCurrentScroll = false
        isScrolling = false
        if infinite {
            checkInfiniteLoad()
        }
        trimDistantChapters()
    }

    // check if at the top or bottom to append the next/prev chapter
    func checkInfiniteLoad() {
        // prepend previous chapter
        if !loadingPrevious {
            let topPath = getCurrentPagePath(pos: .top)
            if topPath == nil || (topPath?.section == 0 && topPath?.row == 0) {
                loadingPrevious = true
                Task {
                    await prependPreviousChapter()
                    loadingPrevious = false
                }
            }
        }
        // a missing path means the bottom of the screen is past the last page
        let bottomPath = getCurrentPagePath(pos: .bottom)

        // mark the current chapter completed at the end of its own section, which isn't
        // necessarily the last one now that the next chapter can be appended early
        if
            let chapter,
            let chapterIndex = chapters.firstIndex(of: chapter),
            let chapterPages = pages[safe: chapterIndex],
            bottomPath == nil || (bottomPath?.section == chapterIndex && bottomPath?.item == chapterPages.count - 1)
        {
            delegate?.setCompleted()
        }

        checkNextChapterPreloadIfNeeded()
    }

    private func checkNextChapterPreloadIfNeeded() {
        guard
            infinite,
            !loadingNext,
            !isSliding,
            !isZooming,
            !pages.isEmpty
        else { return }

        let lastSection = pages.count - 1
        guard let lastSectionPages = pages[safe: lastSection], !lastSectionPages.isEmpty else { return }
        let lastItem = lastSectionPages.count - 1
        let remainingDistance = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        let nearBottomByOffset = scrollView.bounds.height > 0 && remainingDistance < scrollView.bounds.height * 3.5

        // Fast-path skip expensive bottom hit-test while still far from the bottom of the scroll view
        if !nearBottomByOffset, scrollView.bounds.height > 0, remainingDistance > scrollView.bounds.height * 6 {
            return
        }

        let bottomPath = getCurrentPagePath(pos: .bottom)

        let atEnd = bottomPath == nil || (bottomPath?.section == lastSection && bottomPath?.item == lastItem)
        let preloadPageWindow = max(pagesToPreload + 4, 6)
        let nearLastPages = bottomPath?.section == lastSection
            && (lastItem - (bottomPath?.item ?? lastItem) <= preloadPageWindow
                || (lastItem > 0 && Double(bottomPath?.item ?? 0) / Double(lastItem) >= 0.65))

        if atEnd || nearLastPages || nearBottomByOffset {
            loadingNext = true
            Task {
                await appendNextChapter()
                loadingNext = false
            }
        }
    }

    /// Prepend the previous chapter's pages
    func prependPreviousChapter() async {
        guard let prevChapter = delegate?.getPreviousChapter() else { return }
        guard !chapters.contains(prevChapter) else { return }
        // hold our own reference
        let preloadedPages = await viewModel.preload(chapter: prevChapter)

        // check if pages failed to load
        if preloadedPages.isEmpty {
            return
        }

        // The preload awaits the network, so the user may have jumped to
        // another chapter (e.g. via the chapter list) in the meantime.
        // Only prepend the chapter that is still the immediate previous
        // one, or the current chapter itself.
        guard !chapters.contains(prevChapter),
              delegate?.getPreviousChapter() == prevChapter || chapter == prevChapter
        else { return }

        // wait until zooming and scrolling stops
        while isZooming || isScrolling {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        var chapterPages = [Page(
            type: .prevInfoPage,
            sourceId: viewModel.source?.key ?? viewModel.manga.sourceKey,
            chapterId: prevChapter.key,
            index: -1
        )] + preloadedPages
        // A trimmed chapter may have owned the separator before the retained neighbor.
        if pages.first?.first?.type == .imagePage {
            chapterPages.append(Page(
                type: .nextInfoPage,
                sourceId: viewModel.source?.key ?? viewModel.manga.sourceKey,
                chapterId: prevChapter.key,
                index: -2
            ))
        }
        chapters.insert(prevChapter, at: 0)
        pages.insert(chapterPages, at: 0)

        let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
        layout?.preserveOffsetAcrossChangeAbove()

        // disable animations and adjust offset before re-enabling
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        await collectionNode.performBatch(animated: false) {
            collectionNode.insertSections(IndexSet(integer: 0))
        }

        // settle the insert's offset adjustment before the trim changes the content size
        collectionNode.view.layoutIfNeeded()

        // trim the newest section once the window is full
        let trimIndex = pages.count - 1
        if !loadingNext, canTrimSection(at: trimIndex) {
            chapters.removeLast()
            pages.removeLast()
            await collectionNode.performBatch(animated: false) {
                collectionNode.deleteSections(IndexSet(integer: trimIndex))
            }
        }

        self.scrollView.contentOffset = self.collectionNode.contentOffset
        self.zoomView.adjustContentSize()
        CATransaction.commit()
    }

    /// Append the next chapter's pages
    func appendNextChapter() async {
        guard let nextChapter = delegate?.getNextChapter() else { return }
        guard !chapters.contains(nextChapter) else { return }
        let preloadedPages = await viewModel.preload(chapter: nextChapter)

        // check if pages failed to load
        if preloadedPages.isEmpty {
            return
        }

        // The preload awaits the network, so the user may have jumped to
        // another chapter (e.g. via the chapter list) in the meantime.
        // Only append the chapter that is still the immediate next one,
        // or the current chapter itself.
        guard !chapters.contains(nextChapter),
              delegate?.getNextChapter() == nextChapter || chapter == nextChapter
        else { return }

        // Only wait for active zooming; inserting at the bottom while scrolling does not shift
        // visible pages above and avoids forcing the user to stop at the chapter boundary.
        while isZooming {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        Task { [chapterLoader, source = viewModel.source] in
            await chapterLoader.registerNextChapterPreview(
                chapterKey: nextChapter.key,
                pages: preloadedPages,
                count: 6,
                source: source
            )
        }

        var chapterPages = preloadedPages + [Page(
            type: .nextInfoPage,
            sourceId: viewModel.source?.key ?? viewModel.manga.sourceKey,
            chapterId: nextChapter.id,
            index: -2
        )]
        // A trimmed chapter may have owned the separator after the retained neighbor.
        if pages.last?.last?.type == .imagePage {
            chapterPages.insert(Page(
                type: .prevInfoPage,
                sourceId: viewModel.source?.key ?? viewModel.manga.sourceKey,
                chapterId: nextChapter.key,
                index: -1
            ), at: 0)
        }
        chapters.append(nextChapter)
        pages.append(chapterPages)

        // disable animations and adjust offset before re-enabling
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        await collectionNode.performBatch(animated: false) {
            collectionNode.insertSections(IndexSet(integer: pages.count - 1))
        }

        collectionNode.view.layoutIfNeeded()

        var didTrimTopSection = false
        if !loadingPrevious, !isScrolling, !isZooming, canTrimSection(at: 0) {
            // preserve the visible cell as its section index changes
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
            layout?.preserveOffsetAcrossChangeAbove()
            chapters.removeFirst()
            pages.removeFirst()
            await collectionNode.performBatch(animated: false) {
                collectionNode.deleteSections(IndexSet(integer: 0))
            }
            didTrimTopSection = true
        }

        if didTrimTopSection {
            scrollView.contentOffset = self.collectionNode.contentOffset
        } else {
            self.collectionNode.contentOffset = self.scrollView.contentOffset
        }
        zoomView.adjustContentSize()
        CATransaction.commit()
    }

    /// Switch current chapter to previous
    func movePreviousChapter() {
        guard
            let currChapter = chapter,
            let chapterIndex = chapters.firstIndex(of: currChapter),
            let chapter = chapters[safe: chapterIndex - 1],
            let pages = pages[safe: chapterIndex - 1],
            // Don't switch into a chapter with no readable pages (e.g.
            // its page list failed to load on a bad network): switching
            // there would immediately trigger another switch past it.
            pages.contains(where: { $0.type == .imagePage })
        else { return }
        self.chapter = chapter
        scrubSettledUntil = 0
        scrubSettledOffsetY = nil
        updateDoubleTapZoomSetting()
        let imagePages = pages.filter { $0.type == .imagePage }
        delegate?.setChapter(chapter)
        delegate?.setPages(imagePages)
        viewModel.setPages(chapter: chapter, pages: pages)
        Task { [chapterLoader, source = viewModel.source] in
            await chapterLoader.registerChapter(
                chapterKey: chapter.key,
                pages: imagePages,
                startIndex: max(imagePages.count - 1, 0),
                source: source
            )
        }
        trimDistantChapters()
    }

    /// Switch current chapter to next
    func moveNextChapter() {
        guard
            let currChapter = chapter,
            let chapterIndex = chapters.firstIndex(of: currChapter),
            let chapter = chapters[safe: chapterIndex + 1],
            let pages = pages[safe: chapterIndex + 1],
            // Don't switch into a chapter with no readable pages (e.g.
            // its page list failed to load on a bad network): switching
            // there would immediately trigger another switch past it.
            pages.contains(where: { $0.type == .imagePage })
        else { return }
        self.chapter = chapter
        scrubSettledUntil = 0
        scrubSettledOffsetY = nil
        updateDoubleTapZoomSetting()
        let imagePages = pages.filter { $0.type == .imagePage }
        delegate?.setChapter(chapter)
        delegate?.setPages(imagePages)
        viewModel.setPages(chapter: chapter, pages: pages)
        Task { [chapterLoader, source = viewModel.source] in
            await chapterLoader.registerChapter(
                chapterKey: chapter.key,
                pages: imagePages,
                startIndex: 0,
                source: source
            )
        }
        trimDistantChapters()
    }

    /// Refresh info page chapter info
    func refreshInfoPages() {
        let paths = pages.enumerated().flatMap { section, pages in
            pages.enumerated().compactMap { item, page in
                if page.type != .imagePage {
                    return IndexPath(item: item, section: section)
                } else {
                    return nil
                }
            }
        }
        collectionNode.performBatchUpdates {
            collectionNode.reloadItems(at: paths)
        } completion: { finished in
            if finished {
                Task { @MainActor in
                    self.zoomView.adjustContentSize()
                }
            }
        }
    }
}

// MARK: - Reader Delegate
extension ReaderWebtoonViewController: ReaderReaderDelegate {
    func moveLeft() {
        let step = collectionNode.bounds.height * verticalScrollMode.tapStepMultiplier
        let animated = verticalScrollMode.tapAnimated(
            defaultAnimateSetting: UserDefaults.standard.bool(forKey: "Reader.animatePageTransitions")
        )
        let offset = CGPoint(
            x: collectionNode.contentOffset.x,
            y: max(0, collectionNode.contentOffset.y - step)
        )
        scrollView.setContentOffset(offset, animated: animated)
    }

    func moveRight() {
        let step = collectionNode.bounds.height * verticalScrollMode.tapStepMultiplier
        let animated = verticalScrollMode.tapAnimated(
            defaultAnimateSetting: UserDefaults.standard.bool(forKey: "Reader.animatePageTransitions")
        )
        let offset = CGPoint(
            x: collectionNode.contentOffset.x,
            y: min(
                scrollView.contentSize.height - scrollView.bounds.height,
                collectionNode.contentOffset.y + step
            )
        )
        scrollView.setContentOffset(offset, animated: animated)
    }

    private func targetOffsetAndPage(forSliderValue value: CGFloat) -> (offsetY: CGFloat, targetPage: Int)? {
        guard
            let chapter = chapter,
            let chapterIndex = chapters.firstIndex(of: chapter),
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout,
            let currentPages = pages[safe: chapterIndex]
        else { return nil }

        let hasStartInfo = currentPages.first?.type != .imagePage
        let hasEndInfo = currentPages.last?.type != .imagePage
        let firstImageItem = hasStartInfo ? 1 : 0
        let imagePageCount = currentPages.count - (hasStartInfo ? 1 : 0) - (hasEndInfo ? 1 : 0)
        guard imagePageCount > 0 else { return nil }

        let clampedValue = min(max(value, 0), 1)

        func topY(forImageIndex imageIdx: Int) -> CGFloat {
            let item = firstImageItem + imageIdx
            if let attr = layout.layoutAttributesForItem(at: IndexPath(item: item, section: chapterIndex)) {
                return attr.frame.minY
            }
            var y: CGFloat = 0
            for sec in 0..<chapterIndex {
                y += layout.getHeightFor(section: sec)
            }
            if item > 0 {
                y += layout.getHeightFor(section: chapterIndex, range: 0..<item)
            }
            return y
        }

        let rawY: CGFloat
        let targetPage: Int
        if imagePageCount == 1 {
            rawY = topY(forImageIndex: 0)
            targetPage = 1
        } else {
            // Map slider value linearly across page indices (consistent with the toolbar's
            // (page - 1) / (totalPages - 1) progress scale), so uneven loaded vs placeholder
            // heights never cause the viewport or slider thumb to snap backward on release.
            let exactPos = clampedValue * CGFloat(imagePageCount - 1)
            let lowerIdx = min(max(Int(floor(exactPos)), 0), imagePageCount - 1)
            let upperIdx = min(lowerIdx + 1, imagePageCount - 1)
            let fraction = exactPos - CGFloat(lowerIdx)
            let lowerY = topY(forImageIndex: lowerIdx)
            let upperY = upperIdx == lowerIdx ? lowerY : topY(forImageIndex: upperIdx)
            rawY = lowerY + (upperY - lowerY) * fraction
            targetPage = min(max(Int(round(exactPos)) + 1, 1), imagePageCount)
        }

        let contentHeight = max(scrollView.contentSize.height, layout.collectionViewContentSize.height)
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(
            minY,
            contentHeight - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        return (min(max(rawY, minY), maxY), targetPage)
    }

    func sliderMoved(value: CGFloat) {
        isSliding = true
        restorePreloadRange()

        guard let (targetY, targetPage) = targetOffsetAndPage(forSliderValue: value) else { return }
        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: targetY)
        scrollView.setContentOffset(targetOffset, animated: false)
        collectionNode.contentOffset = targetOffset

        delegate?.displayPage(targetPage)

        if lastScrubFocusPage != targetPage, let chapter {
            lastScrubFocusPage = targetPage
            let focusIndex = max(0, targetPage - 1)
            Task { [chapterLoader] in
                await chapterLoader.updateFocus(chapterKey: chapter.key, pageIndex: focusIndex)
            }
        }
    }

    func sliderStopped(value: CGFloat) {
        let clampedValue = min(max(value, 0), 1)
        if let (targetY, targetPage) = targetOffsetAndPage(forSliderValue: clampedValue) {
            let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: targetY)
            scrollView.setContentOffset(targetOffset, animated: false)
            collectionNode.contentOffset = targetOffset

            scrubSettledOffsetY = targetY
            scrubSettledUntil = CACurrentMediaTime() + 1.2
            isSliding = false
            isScrolling = false
            lastScrubFocusPage = nil
            previousPage = targetPage

            delegate?.setCurrentPage(targetPage, position: nil)
            // Keep the slider thumb locked to the exact scrubbed position instead of
            // snapping back to a discrete page tick or midpoint-recalculated offset.
            delegate?.setSliderOffset(clampedValue)

            if let chapter {
                let focusIndex = max(0, targetPage - 1)
                Task { [chapterLoader] in
                    await chapterLoader.updateFocus(chapterKey: chapter.key, pageIndex: focusIndex)
                }
            }
            if infinite {
                checkNextChapterPreloadIfNeeded()
            }
        } else {
            isSliding = false
            lastScrubFocusPage = nil
            scrollViewDidScroll(scrollView)
        }
    }

    func setChapter(_ chapter: AidokuRunner.Chapter, startPage: Int) {
        chapterLoadTask?.cancel()
        scrubSettledOffsetY = nil
        scrubSettledUntil = 0
        lastScrubFocusPage = nil
        let isChapterChange = chapter.id != self.chapter?.id
        self.chapter = chapter
        updateDoubleTapZoomSetting()
        chapters = [chapter]

        if isChapterChange {
            // Jump to the new chapter at once instead of leaving the old
            // chapter on screen until its page list finishes loading:
            // clear the displayed pages now; the loading task below
            // refills them when they arrive.
            pages = []
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.collectionNode.reloadData()
            }
        }

        chapterLoadTask = Task { [weak self] in
            guard let self else { return }
            if isChapterChange {
                // Cancel in-flight image fetches for the previous chapter (keeping its disk cache)
                // so the source interpreter & network pool are completely free for getPageList.
                await self.chapterLoader.pauseForChapterSwitch()
            }
            guard !Task.isCancelled, self.chapter?.id == chapter.id else { return }

            await self.viewModel.loadPages(chapter: chapter)
            guard !Task.isCancelled, self.chapter?.id == chapter.id else { return }

            self.delegate?.setPages(self.viewModel.pages)
            if self.viewModel.pages.isEmpty {
                await self.chapterLoader.resumeAfterChapterSwitch()
                self.pages = []
                await self.collectionNode.reloadData()
                return
            }
            let sourceId = self.viewModel.source?.key ?? self.viewModel.manga.sourceKey
            let imagePages = self.viewModel.pages
            self.pages = [[
                Page(
                    type: .prevInfoPage,
                    sourceId: sourceId,
                    chapterId: chapter.key,
                    index: -1
                )
            ] + imagePages + [
                Page(
                    type: .nextInfoPage,
                    sourceId: sourceId,
                    chapterId: chapter.key,
                    index: -2
                )
            ]]

            var startPage = startPage
            if startPage < 1 {
                startPage = 1
            } else if startPage > imagePages.count {
                startPage = imagePages.count
            }

            // Immediately start sequential chapter loading without waiting for the user to scroll.
            let focusIndex = max(0, startPage - 1)
            Task { [chapterLoader = self.chapterLoader, source = self.viewModel.source] in
                await chapterLoader.registerChapter(
                    chapterKey: chapter.key,
                    pages: imagePages,
                    startIndex: focusIndex,
                    source: source
                )
            }

            await self.collectionNode.reloadData()
            guard !Task.isCancelled, self.chapter?.id == chapter.id else { return }
            self.zoomView.adjustContentSize()

            // scroll to first page
            self.collectionNode.scrollToItem(
                at: IndexPath(row: startPage, section: 0),
                at: .top,
                animated: false
            )
            self.scrollView.contentOffset = self.collectionNode.contentOffset
            // Activate full Texture preload range immediately on chapter open.
            self.restorePreloadRange()
            if self.infinite {
                self.checkNextChapterPreloadIfNeeded()
            }
        }
    }
}

// MARK: - Collection View Delegate
extension ReaderWebtoonViewController: ASCollectionDelegate {

    // Refresh info pages after they move off screen
    func collectionNode(_ collectionNode: ASCollectionNode, didEndDisplayingItemWith node: ASCellNode) {
        guard needsInfoRefresh else { return }
        if node is ReaderWebtoonTransitionNode {
            needsInfoRefresh = false
            refreshInfoPages()
        }
    }
}

// MARK: - Data Source
extension ReaderWebtoonViewController: ASCollectionDataSource {

    func numberOfSections(in collectionNode: ASCollectionNode) -> Int {
        pages.count
    }

    func collectionNode(
        _ collectionNode: ASCollectionNode,
        numberOfItemsInSection section: Int
    ) -> Int {
        pages[section].count
    }

    func collectionNode(
        _ collectionNode: ASCollectionNode,
        nodeBlockForItemAt indexPath: IndexPath
    ) -> ASCellNodeBlock {
        guard let chapter else { return { ASCellNode() } }
        var page = pages[indexPath.section][indexPath.item]
        if page.type == .imagePage {
            // image page
            let sectionChapterKey = chapters[safe: indexPath.section]?.key ?? page.chapterId
            return { [weak self] in
                guard
                    let self,
                    let temporaryPageStore = self.viewModel.temporaryPageStore
                else {
                    return ASCellNode()
                }
                let cell = ReaderWebtoonPageNode(
                    source: self.viewModel.source,
                    page: page,
                    chapterKey: sectionChapterKey,
                    temporaryPageStore: temporaryPageStore,
                    chapterCache: self.chapterCache,
                    chapterLoader: self.chapterLoader,
                    pillarboxLayoutState: self.pillarboxLayoutState
                )
                cell.delegate = self
                if #available(iOS 18.0, *) {
                    self.bindDictionaryOverlayTap(to: cell)
                }
                return cell
            }
        } else {
            // transition page
            let chapterIndex = chapters.firstIndex(of: chapter) ?? 0

            // determine page type
            if (indexPath.section == chapterIndex && indexPath.item == 0)
                || (indexPath.section == chapterIndex - 1 && indexPath.item > 0) {
                page.type = .prevInfoPage
            } else {
                page.type = .nextInfoPage
            }

            let to = page.type == .prevInfoPage
                ? self.delegate?.getPreviousChapter()
                : self.delegate?.getNextChapter()
            return {
                ReaderWebtoonTransitionNode(
                    transition: .init(
                        type: page.type == .prevInfoPage ? .prev : .next,
                        from: chapter,
                        to: to
                    ),
                    pillarboxLayoutState: self.pillarboxLayoutState
                )
            }
        }
    }
}
