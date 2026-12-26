//
//  ReaderWebtoonPageNode.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 3/1/23.
//

import AidokuRunner
import AsyncDisplayKit
import Gifu
import Nuke
import SwiftUI
import Vision
import VisionKit
import ZIPFoundation

final class ReaderWebtoonPageRatioCache: @unchecked Sendable {
    static let shared = ReaderWebtoonPageRatioCache()

    private let lock = NSLock()
    private var ratios: [String: CGFloat] = [:]
    private var insertionOrder: [String] = []
    private let maxEntries = 1200

    func ratio(for key: String) -> CGFloat? {
        lock.lock()
        let value = ratios[key]
        lock.unlock()
        return value
    }

    func set(_ ratio: CGFloat, for key: String) {
        guard ratio.isFinite, ratio > 0.05, ratio < 50 else { return }
        lock.lock()
        if ratios[key] == nil {
            insertionOrder.append(key)
            if insertionOrder.count > maxEntries {
                let evicted = insertionOrder.removeFirst()
                ratios.removeValue(forKey: evicted)
            }
        }
        ratios[key] = ratio
        lock.unlock()
    }
}

final class WebtoonPageRetryButton: UIButton {
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.filled()
        config.title = NSLocalizedString("WEBTOON_TAP_TO_RETRY")
        config.image = UIImage(systemName: "arrow.clockwise")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        config.baseForegroundColor = UIColor.label
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        configuration = config
        titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        addTarget(self, action: #selector(didTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func didTap() {
        onTap?()
    }
}

class ReaderWebtoonPageNode: BaseObservingCellNode {
    let source: AidokuRunner.Source?
    let page: Page
    let chapterKey: String
    let temporaryPageStore: ReaderTemporaryPageStore
    let chapterCache: ReaderChapterCache
    let chapterLoader: ReaderChapterLoader
    let pillarboxLayoutState: ReaderPillarboxLayoutState

    weak var delegate: ReaderWebtoonViewController?

    var image: UIImage? {
        didSet {
            guard let image, image.size.width > 0 else { return }
            let computed = image.size.height / image.size.width
            ratio = computed
            ReaderWebtoonPageRatioCache.shared.set(computed, for: page.key)
        }
    }
    var text: String?
    var ratio: CGFloat?

    private var displayedImageIdentifier: ObjectIdentifier?
    private var hasConfiguredContextMenu = false
    private var lastLaidOutRatio: CGFloat?
    private var isImageLaidOut = false
    private var needsDeferredDisplayTransition = false
    private var isInDisplayRange = false

    private var pageLoadTask: Task<Void, Never>?
    private var imageProcessingTask: Task<UIImage?, Never>?

    private var shouldShowLiveTextButton = false
    private var liveTextAnalysisTask: Task<Void, Never>?

    private var hasScheduledDictionaryTextAnalysis = false
    private var needsDictionaryOverlayRender = false
    private var dictionaryAnalysisTask: Task<Void, Never>?
    var onDictionaryOverlayTap: ((String, String, CGRect, [CGRect]) -> Void)? {
        get { dictionaryOverlayController.onLookup }
        set { dictionaryOverlayController.onLookup = newValue }
    }
    private let dictionaryOverlayController = DictionaryOverlayController()

    private var _textRecognizer: Any?
    @available(iOS 18.0, *)
    var textRecognizer: TextRecognizer? {
        get { _textRecognizer as? TextRecognizer }
        set { _textRecognizer = newValue }
    }

    private var currentImageRequest: ImageRequest?

    var pillarbox = UserDefaults.standard.bool(forKey: "Reader.pillarbox")
    var pillarboxAmount = CGFloat(UserDefaults.standard.double(forKey: "Reader.pillarboxAmount"))
    var pillarboxOrientation = UserDefaults.standard.string(forKey: "Reader.pillarboxOrientation")

    static let defaultRatio: CGFloat = 1.435

    private var pageWidth: CGFloat {
        calculatedSize.width
    }

    var progressView: CircularProgressView {
        (progressNode.view as? CircularProgressView)!
    }

    lazy var imageNode: GIFImageNode = {
        let node = GIFImageNode()
        node.alpha = 0
        node.contentMode = .scaleToFill
        node.shouldAnimateSizeChanges = false
        node.isUserInteractionEnabled = false
        return node
    }()

    lazy var textNode = HostingNode(content: MarkdownView(page.text ?? ""))

    lazy var progressNode = ASCellNode(viewBlock: {
        CircularProgressView()
    })

    lazy var retryButtonNode: ASDisplayNode = {
        let node = ASDisplayNode { [weak self] in
            let button = WebtoonPageRetryButton()
            button.onTap = { [weak self] in
                self?.handleRetryButtonTap()
            }
            return button
        }
        node.isHidden = true
        node.isUserInteractionEnabled = false
        node.style.preferredSize = CGSize(width: 210, height: 44)
        return node
    }()

    init(
        source: AidokuRunner.Source?,
        page: Page,
        chapterKey: String,
        temporaryPageStore: ReaderTemporaryPageStore,
        chapterCache: ReaderChapterCache,
        chapterLoader: ReaderChapterLoader,
        pillarboxLayoutState: ReaderPillarboxLayoutState
    ) {
        self.source = source
        self.page = page
        self.chapterKey = chapterKey
        self.temporaryPageStore = temporaryPageStore
        self.chapterCache = chapterCache
        self.chapterLoader = chapterLoader
        self.pillarboxLayoutState = pillarboxLayoutState
        let cachedRatio = ReaderWebtoonPageRatioCache.shared.ratio(for: page.key)
        self.ratio = cachedRatio
        self.lastLaidOutRatio = nil
        super.init()

        automaticallyManagesSubnodes = true
        shouldAnimateSizeChanges = false

        addObserver(forName: "Reader.pillarbox") { [weak self] notification in
            self?.pillarbox = notification.object as? Bool ?? false
            self?.transition(forceLayout: true)
        }
        addObserver(forName: "Reader.pillarboxAmount") { [weak self] notification in
            guard let doubleValue = notification.object as? Double else { return }
            self?.pillarboxAmount = CGFloat(doubleValue)
            self?.transition(forceLayout: true)
        }
        addObserver(forName: "Reader.pillarboxOrientation") { [weak self] notification in
            self?.pillarboxOrientation = notification.object as? String ?? "both"
            self?.transition(forceLayout: true)
        }
        addObserver(forName: UIApplication.didReceiveMemoryWarningNotification.rawValue) { [weak self] _ in
            self?.handleMemoryWarning()
        }
    }

    deinit {
        cancelPageLoad()
        cancelLiveTextAnalysis()
        cancelDictionaryTextAnalysis()
    }

    override func layout() {
        super.layout()

        if needsDeferredDisplayTransition, pageWidth > 0, (image != nil || text != nil) {
            needsDeferredDisplayTransition = false
            transition()
        } else if
            image != nil,
            imageNode.supernode === self,
            !imageNode.bounds.isEmpty,
            imageNode.alpha < 1
        {
            imageNode.alpha = 1
            progressNode.isHidden = true
            isImageLaidOut = true
        }

        if needsDictionaryOverlayRender {
            renderDictionaryOverlaysIfNeeded()
        }
    }

    override func didEnterPreloadState() {
        super.didEnterPreloadState()
        startPageLoad()
    }

    override func didExitPreloadState() {
        super.didExitPreloadState()
        cancelPageLoad()

        // Release decoded bitmaps for pages that were preloaded (e.g. during fast scroll or slider jump)
        // and exited preload range without ever entering display state.
        guard !isVisible, !isInDisplayRange else { return }
        if let delegate, delegate.isZooming {
            return
        }
        clearDisplayedImage()
        text = nil
        imageNode.alpha = 0
        textNode.alpha = 0
        progressNode.isHidden = false
        retryButtonNode.isHidden = true
        retryButtonNode.isUserInteractionEnabled = false
    }

    override func didEnterVisibleState() {
        super.didEnterVisibleState()
        displayPage()
    }

    override func didEnterDisplayState() {
        super.didEnterDisplayState()
        isInDisplayRange = true
        displayPage()
    }

    override func didExitDisplayState() {
        super.didExitDisplayState()
        isInDisplayRange = false
        guard !isVisible else { return }

        // don't hide images if zooming in/out
        if let delegate, delegate.isZooming {
            return
        }

        cancelLiveTextAnalysis()
        cancelDictionaryTextAnalysis()
        clearDisplayedImage()
        clearDictionaryOverlays()
        hasScheduledDictionaryTextAnalysis = false
        needsDictionaryOverlayRender = false

        text = nil
        imageNode.alpha = 0
        textNode.alpha = 0
        progressNode.isHidden = false
        retryButtonNode.isHidden = true
        retryButtonNode.isUserInteractionEnabled = false
    }

    override func animateLayoutTransition(_ context: ASContextTransitioning) {
        // Apply final frames and reveal the decoded image atomically in one
        // transaction so progressNode never hides before imageNode is opaque
        // (eliminates the black flash after each page finishes loading).
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let targetImageFrame = context.finalFrame(for: self.imageNode)
        let targetTextFrame = context.finalFrame(for: self.textNode)
        if !targetImageFrame.isEmpty {
            self.imageNode.frame = targetImageFrame
        }
        if !targetTextFrame.isEmpty {
            self.textNode.frame = targetTextFrame
        }

        if self.image != nil {
            self.imageNode.alpha = 1
            self.progressNode.isHidden = true
            self.retryButtonNode.isHidden = true
            self.retryButtonNode.isUserInteractionEnabled = false
            self.isImageLaidOut = self.imageNode.supernode === self && !self.imageNode.bounds.isEmpty
        } else if self.text != nil {
            self.textNode.alpha = 1
            self.progressNode.isHidden = true
            self.retryButtonNode.isHidden = true
            self.retryButtonNode.isUserInteractionEnabled = false
        } else {
            self.imageNode.alpha = 0
            self.textNode.alpha = 0
        }

        CATransaction.commit()

        // Mark above-viewport offset preservation BEFORE completing the transition so
        // VerticalContentOffsetPreservingLayout.prepare() keeps the visible cell pinned.
        if
            let indexPath,
            let collectionNode = owningNode as? ASCollectionNode,
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout,
            let yOffset = collectionNode.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame.origin.y,
            yOffset < collectionNode.contentOffset.y
        {
            layout.preserveOffsetAcrossChangeAbove()
        }

        context.completeTransition(true)

        if let delegate = self.delegate {
            Task { @MainActor in
                delegate.zoomView.adjustContentSize()
                if !delegate.isContentScrolling && !delegate.isUserScrubbing {
                    delegate.scrollView.contentOffset = delegate.collectionNode.contentOffset
                }
            }
        }
    }
}

extension ReaderWebtoonPageNode {
    func getPillarboxHeight(percent: CGFloat, maxWidth: CGFloat) -> CGFloat {
        guard let image, image.size.width > 0 else { return 0 }
        let width = maxWidth * percent
        return width / image.size.width * image.size.height
    }

    func isPillarboxOrientation() -> Bool {
        pillarboxOrientation == "both"
            || (pillarboxOrientation == "portrait" && pillarboxLayoutState.isPortrait)
            || (pillarboxOrientation == "landscape" && !pillarboxLayoutState.isPortrait)
    }

    override func layoutSpecThatFits(_ constrainedSize: ASSizeRange) -> ASLayoutSpec {
        if let image {
            if pillarbox && isPillarboxOrientation() {
                let percent = (100 - pillarboxAmount) / 100
                let height = getPillarboxHeight(percent: percent, maxWidth: constrainedSize.max.width)

                imageNode.style.width = ASDimensionMakeWithFraction(percent)
                imageNode.style.height = ASDimensionMakeWithPoints(height)
                imageNode.style.alignSelf = .center

                return ASCenterLayoutSpec(
                    horizontalPosition: .center,
                    verticalPosition: .center,
                    sizingOption: [],
                    child: imageNode
                )
            } else {
                let ratio = image.size.width > 0
                    ? image.size.height / image.size.width
                    : Self.defaultRatio
                return ASRatioLayoutSpec(ratio: ratio, child: imageNode)
            }
        } else if text != nil {
            // todo: the text node should probably adjust its size based on the text
            if pillarbox && isPillarboxOrientation() {
                let percent = (100 - pillarboxAmount) / 100
                let ratio = percent * (ratio ?? Self.defaultRatio)

                return ASRatioLayoutSpec(
                    ratio: ratio,
                    child: textNode
                )
            } else {
                return ASRatioLayoutSpec(
                    ratio: ratio ?? Self.defaultRatio,
                    child: textNode
                )
            }
        } else {
            let placeholderOverlay = ASOverlayLayoutSpec(
                child: progressNode,
                overlay: ASCenterLayoutSpec(
                    horizontalPosition: .center,
                    verticalPosition: .center,
                    sizingOption: [],
                    child: retryButtonNode
                )
            )
            if pillarbox && isPillarboxOrientation() {
                let percent = (100 - pillarboxAmount) / 100
                let ratio = percent * (ratio ?? Self.defaultRatio)

                return ASRatioLayoutSpec(
                    ratio: ratio,
                    child: placeholderOverlay
                )
            } else {
                return ASRatioLayoutSpec(
                    ratio: ratio ?? Self.defaultRatio,
                    child: placeholderOverlay
                )
            }
        }
    }
}

extension ReaderWebtoonPageNode {
    @MainActor
    private func effectivePageWidth() -> CGFloat {
        if calculatedSize.width > 0 {
            return calculatedSize.width
        }
        if let width = delegate?.collectionNode.bounds.width, width > 0 {
            return width
        }
        return UIScreen.main.bounds.width
    }

    private func memoryCacheKey(for width: CGFloat) -> String {
        let widthBucket = max(Int(round(width)), 0)
        return chapterCache.decodedMemoryCacheKey(
            chapterKey: chapterKey,
            pageKey: page.key,
            widthBucket: widthBucket
        )
    }

    private func startPageLoad() {
        guard pageLoadTask == nil, image == nil, text == nil else { return }

        // Synchronous memory-cache fast path prevents spinner / black flashes when scrolling back.
        if Thread.isMainThread, page.image == nil, page.text == nil, page.base64 == nil {
            let width = MainActor.assumeIsolated { effectivePageWidth() }
            let memKey = memoryCacheKey(for: width)
            if let cached = chapterCache.cachedDecodedPage(chapterKey: chapterKey, cacheKey: memKey) {
                self.image = cached.image
                if let gifData = cached.gifData {
                    self.imageNode.animate(withGIFData: gifData)
                }
                if isNodeLoaded {
                    displayPage()
                }
                return
            }
        }

        pageLoadTask = Task { [weak self] in
            guard let self else { return }
            await self.loadPage()
            self.pageLoadTask = nil
        }
    }

    private func cancelPageLoad() {
        pageLoadTask?.cancel()
        pageLoadTask = nil

        imageProcessingTask?.cancel()
        imageProcessingTask = nil
    }

    func loadPage(forceRefresh: Bool = false) async {
        guard image == nil, text == nil, !Task.isCancelled else { return }

        if !forceRefresh, page.image == nil, page.text == nil, page.base64 == nil {
            let width = await MainActor.run { self.effectivePageWidth() }
            let memKey = memoryCacheKey(for: width)
            if let cached = chapterCache.cachedDecodedPage(chapterKey: chapterKey, cacheKey: memKey) {
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.image = cached.image
                    if let gifData = cached.gifData {
                        self.imageNode.animate(withGIFData: gifData)
                    }
                    if self.isNodeLoaded {
                        self.displayPage()
                    }
                }
                return
            }
        }

        await MainActor.run {
            guard !Task.isCancelled else { return }
            imageNode.alpha = 0
            textNode.alpha = 0
            progressNode.isHidden = false
            progressNode.isUserInteractionEnabled = false
            retryButtonNode.isHidden = true
            retryButtonNode.isUserInteractionEnabled = false
        }
        guard !Task.isCancelled else { return }

        if let image = page.image {
            self.image = image
            if isNodeLoaded {
                displayPage()
            }
        } else if let zipURL = page.zipURL, let url = URL(string: zipURL), let filePath = page.imageURL {
            await loadImage(zipURL: url, filePath: filePath, forceRefresh: forceRefresh)
        } else if let urlString = page.imageURL, let url = URL(string: urlString) {
            await loadImage(url: url, context: page.context, forceRefresh: forceRefresh)
        } else if let base64 = page.base64 {
            await loadImage(base64: base64)
        } else if let text = page.text {
            loadText(text)
        } else {
            await MainActor.run {
                showLoadFailure()
            }
        }
    }

    @MainActor
    private func showLoadFailure() {
        progressView.setProgress(value: 0, withAnimation: true)
        guard image == nil, text == nil else { return }
        progressNode.isHidden = true
        retryButtonNode.isHidden = false
        retryButtonNode.isUserInteractionEnabled = true
    }

    private func handleRetryButtonTap() {
        cancelPageLoad()
        let host = page.imageURL.flatMap { URL(string: $0)?.host }
        pageLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await ReaderNetworkRecovery.shared.recordImageFailure(
                host: host,
                source: self.source,
                isTimeoutOrNetwork: true,
                forceSessionReset: true
            )
            _ = await self.reloadCurrentImage()
            self.pageLoadTask = nil
        }
    }

    private func loadImage(url: URL, context: PageContext?, forceRefresh: Bool = false) async {
        let (width, displayScale) = await MainActor.run { (self.effectivePageWidth(), UIScreen.main.scale) }
        let memKey = memoryCacheKey(for: width)

        if !forceRefresh, let cached = chapterCache.cachedDecodedPage(chapterKey: chapterKey, cacheKey: memKey) {
            await applyDecodedPage(cached)
            return
        }

        if url.isFileURL {
            do {
                let decoded = try await ReaderPageDecoder.decodeLocalFile(
                    url: url,
                    pageWidth: width,
                    displayScale: displayScale,
                    prepareForWebtoon: true
                )
                guard !Task.isCancelled else { return }
                chapterCache.storeDecodedPage(decoded, chapterKey: chapterKey, pageKey: page.key, cacheKey: memKey)
                await applyDecodedPage(decoded)
            } catch {
                guard !Task.isCancelled else { return }
                await showLoadFailure()
            }
            return
        }

        do {
            let payload = try await chapterLoader.loadPagePayload(
                chapterKey: chapterKey,
                page: page,
                source: source,
                forceRefresh: forceRefresh
            ) { [weak self] completed, total in
                guard total > 0 else { return }
                let value = Float(completed) / Float(total)
                Task { @MainActor [weak self] in
                    guard let self, self.isNodeLoaded else { return }
                    self.progressView.setProgress(value: value, withAnimation: false)
                }
            }
            guard !Task.isCancelled else { return }

            let decoded = try await ReaderPageDecoder.decode(
                payload: payload,
                url: url,
                source: source,
                pageContext: context,
                pageWidth: width,
                displayScale: displayScale,
                prepareForWebtoon: true
            )
            guard !Task.isCancelled else { return }
            chapterCache.storeDecodedPage(decoded, chapterKey: chapterKey, pageKey: page.key, cacheKey: memKey)
            await applyDecodedPage(decoded)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if let source, source.features.processesPages {
                if let fallback = await ReaderPageDecoder.decodeWithInterceptorWithoutImage(
                    url: url,
                    source: source,
                    pageContext: context,
                    pageWidth: width,
                    displayScale: displayScale,
                    prepareForWebtoon: true
                ) {
                    guard !Task.isCancelled else { return }
                    chapterCache.storeDecodedPage(fallback, chapterKey: chapterKey, pageKey: page.key, cacheKey: memKey)
                    await applyDecodedPage(fallback)
                    return
                }
            }
            await showLoadFailure()
        }
    }

    @MainActor
    private func applyDecodedPage(_ decoded: ReaderDecodedPage) {
        guard !Task.isCancelled else { return }
        self.image = decoded.image
        if let gifData = decoded.gifData {
            self.imageNode.animate(withGIFData: gifData)
        }
        if self.isNodeLoaded {
            self.displayPage()
        }
    }

    private func loadImage(base64: String) async {
        let fullKey = "\(page.key)-\(ImageProcessingSettingsKey.getProcessorSettingsKey())"
        let request = ImageRequest(
            id: fullKey,
            data: { Data() },
            userInfo: [:]
        )

        // Store current image request for reload functionality
        self.currentImageRequest = request

        progressNode.isHidden = false

        // check cache
        if ImagePipeline.shared.cache.containsCachedImage(for: request) {
            let imageContainer = ImagePipeline.shared.cache.cachedImage(for: request)
            image = imageContainer?.image
            if isNodeLoaded {
                displayPage()
            }
            return
        }

        let downsampleWidth = pageWidth
        let shouldDownsample = UserDefaults.standard.bool(forKey: "Reader.downsampleImages") && downsampleWidth > 0

        let processingTask = Task.detached { () -> UIImage? in
            guard
                let imageData = Data(base64Encoded: base64),
                var image = UIImage(data: imageData)
            else {
                return nil
            }

            if UserDefaults.standard.bool(forKey: "Reader.cropBorders") {
                let processor = CropBordersProcessor()
                if let processedImage = processor.process(image) {
                    image = processedImage
                }
            }
            if shouldDownsample {
                let processor = await DownsampleProcessor(width: downsampleWidth)
                if let processedImage = processor.process(image) {
                    image = processedImage
                }
            } else if UserDefaults.standard.bool(forKey: "Reader.upscaleImages") {
                let processor = UpscaleProcessor()
                if let processedImage = processor.process(image) {
                    image = processedImage
                }
            }

            return image
        }
        self.imageProcessingTask = processingTask
        let image = await processingTask.value
        self.imageProcessingTask = nil
        guard !Task.isCancelled else { return }
        guard let image else {
            await showLoadFailure()
            return
        }

        ImagePipeline.shared.cache.storeCachedImage(ImageContainer(image: image), for: request)
        self.image = image
        if isNodeLoaded {
            displayPage()
        }
    }

    private func loadImage(zipURL: URL, filePath: String, forceRefresh: Bool = false) async {
        guard let extractedURL = await self.temporaryPageStore.storeArchiveEntry(
            from: zipURL,
            path: filePath
        ) else {
            await showLoadFailure()
            return
        }
        await loadImage(url: extractedURL, context: nil, forceRefresh: forceRefresh)
    }

    private func loadText(_ text: String) {
        self.text = text
        if isNodeLoaded {
            displayPage()
        }
    }

    func displayPage() {
        guard text != nil || image != nil else {
            startPageLoad()
            return
        }

        if let image {
            let imageId = ObjectIdentifier(image)
            let isMountedWithSize = isImageLaidOut
                && imageNode.supernode === self
                && !imageNode.bounds.isEmpty
            let alreadyDisplayed = displayedImageIdentifier == imageId
                && isMountedWithSize
                && imageNode.alpha >= 0.99
            retryButtonNode.isHidden = true
            retryButtonNode.isUserInteractionEnabled = false

            if displayedImageIdentifier != imageId {
                displayedImageIdentifier = imageId
                imageNode.image = image
            }

            Task { @MainActor in
                imageNode.isUserInteractionEnabled = true
                if !hasConfiguredContextMenu, let delegate {
                    hasConfiguredContextMenu = true
                    imageNode.addInteraction(UIContextMenuInteraction(delegate: delegate))
                }

                if
                    #available(iOS 16.0, *),
                    UserDefaults.standard.bool(forKey: "Reader.liveText"),
                    ImageAnalyzer.isSupported,
                    imageNode.imageAnalaysisInteraction == nil
                {
                    let interaction = ImageAnalysisInteraction()
                    interaction.preferredInteractionTypes = .automatic
                    imageNode.addInteraction(interaction)
                    await analyzeLiveText()
                }

                if isVisible, !hasScheduledDictionaryTextAnalysis {
                    hasScheduledDictionaryTextAnalysis = true
                    scheduleDictionaryTextAnalysis()
                }
            }

            if alreadyDisplayed {
                progressNode.isHidden = true
                return
            }
        } else if let text {
            retryButtonNode.isHidden = true
            retryButtonNode.isUserInteractionEnabled = false
            textNode.content = MarkdownView(text)
            clearDictionaryOverlays()
        }

        transition()
    }

    private func clearDisplayedImage() {
        imageNode.reset()
        image = nil
        displayedImageIdentifier = nil
        isImageLaidOut = false
        needsDeferredDisplayTransition = false
    }

    private func transition(forceLayout: Bool = false) {
        let width = pageWidth
        guard width > 0 else {
            needsDeferredDisplayTransition = true
            return
        }
        needsDeferredDisplayTransition = false
        let targetRatio = if let image, image.size.width > 0 {
            image.size.height / image.size.width
        } else {
            ratio ?? Self.defaultRatio
        }
        let previousRatio = lastLaidOutRatio ?? Self.defaultRatio
        let ratioChanged = abs(targetRatio - previousRatio) > 0.002
        let imageAlreadyMounted = isImageLaidOut
            && imageNode.supernode === self
            && !imageNode.bounds.isEmpty

        if !forceLayout && !ratioChanged && image != nil && imageAlreadyMounted {
            lastLaidOutRatio = targetRatio
            Task { @MainActor in
                guard self.image != nil else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.imageNode.alpha = 1
                self.progressNode.isHidden = true
                self.retryButtonNode.isHidden = true
                self.retryButtonNode.isUserInteractionEnabled = false
                CATransaction.commit()
            }
            return
        }

        lastLaidOutRatio = targetRatio
        let size = CGSize(width: width, height: width * targetRatio)
        frame = CGRect(origin: .zero, size: size)
        transitionLayout(with: ASSizeRange(min: .zero, max: size), animated: true, shouldMeasureAsync: false)
    }

    @MainActor
    private func analyzeLiveText() async {
        guard
            #available(iOS 16.0, *),
            let image,
            (image.cgImage?.height ?? Int(image.size.height * image.scale)) <= 8192
        else {
            return
        }

        if let liveTextAnalysisTask {
            return await liveTextAnalysisTask.value
        }

        liveTextAnalysisTask = Task { @MainActor [weak self] in
            let analyzer = ImageAnalyzer()
            let analysis = try? await analyzer.analyze(image, configuration: .init([.text, .machineReadableCode]))

            guard
                !Task.isCancelled,
                let self,
                let interaction = self.imageNode.imageAnalaysisInteraction
            else {
                return
            }

            interaction.analysis = analysis
            interaction.isSupplementaryInterfaceHidden = !self.shouldShowLiveTextButton
        }

        await liveTextAnalysisTask?.value
    }

    private func cancelLiveTextAnalysis() {
        liveTextAnalysisTask?.cancel()
        liveTextAnalysisTask = nil

        if #available(iOS 16.0, *) {
            Task { @MainActor [weak imageNode] in
                imageNode?.removeImageAnalysisInteraction()
            }
        }
    }

    @MainActor
    private func scheduleDictionaryTextAnalysis() {
        needsDictionaryOverlayRender = false
        clearDictionaryOverlays()

        if #available(iOS 18.0, *) {
            DictionaryTextAnalysisScheduler.schedule(
                task: &dictionaryAnalysisTask,
                recognizer: &textRecognizer,
                image: image,
                language: page.language
            ) { [weak self] in
                self?.renderDictionaryOverlaysIfNeeded()
            }
        }
    }

    private func cancelDictionaryTextAnalysis() {
        if #available(iOS 18.0, *) {
            DictionaryTextAnalysisScheduler.cancel(
                task: &dictionaryAnalysisTask,
                recognizer: textRecognizer
            )
        }
    }

    @MainActor
    func setLiveTextHidden(_ hidden: Bool) {
        if #available(iOS 16.0, *) {
            shouldShowLiveTextButton = !hidden
            // don't hide if the text highlighting is active
            guard imageNode.imageAnalaysisInteraction?.selectableItemsHighlighted == false else { return }
            imageNode.imageAnalaysisInteraction?.isSupplementaryInterfaceHidden = hidden
        }
    }

    private func handleMemoryWarning() {
        cancelLiveTextAnalysis()
        cancelDictionaryTextAnalysis()
        clearDictionaryOverlays()

        // remove data from non-visible pages
        guard !isVisible else { return }

        cancelPageLoad()
        clearDisplayedImage()
        text = nil

        imageNode.alpha = 0
        textNode.alpha = 0
        progressNode.isHidden = false
        retryButtonNode.isHidden = true
        retryButtonNode.isUserInteractionEnabled = false
    }

}

// MARK: - Dictionary Overlay
extension ReaderWebtoonPageNode {
    private func clearDictionaryOverlays() {
        dictionaryOverlayController.clear()
    }

    private func renderDictionaryOverlaysIfNeeded() {
        guard imageNode.bounds.width > 0 else {
            needsDictionaryOverlayRender = true
            return
        }

        needsDictionaryOverlayRender = false
        clearDictionaryOverlays()

        guard
            #available(iOS 18.0, *),
            AppSettings.dictionary.enable.get(),
            AppSettings.dictionary.textOverlayMode.get(),
            let textRecognizer,
            let image,
            let imageView = imageNode.imageView
        else {
            return
        }

        let overlays = textRecognizer.paragraphOverlays(in: imageView, imageSize: image.size)
        dictionaryOverlayController.containerView = imageView
        dictionaryOverlayController.render(overlays: overlays)
    }

    @discardableResult
    func dismissActiveDictionaryOverlay() -> Bool {
        dictionaryOverlayController.dismissActive()
    }

    func setDictionaryOverlayInteractionMode(_ mode: DictionaryOverlayInteractionMode) {
        dictionaryOverlayController.interactionMode = mode
        renderDictionaryOverlaysIfNeeded()
    }
}

// MARK: - Image Reload Functionality
extension ReaderWebtoonPageNode {
    /// Reloads the current image by clearing its cache and re-fetching from the source
    @MainActor
    func reloadCurrentImage() async -> Bool {
        // Clear the cache for the current image
        clearCurrentImageCache()

        // Clear the current image and text to show loading state
        clearDisplayedImage()
        text = nil

        // Reload the image using the original page data
        await loadPage(forceRefresh: true)
        return image != nil || text != nil
    }

    /// Clears the cache entry for the current image
    private func clearCurrentImageCache() {
        chapterCache.removePage(chapterKey: chapterKey, pageKey: page.key)
        let settingsKey = ImageProcessingSettingsKey.getProcessorSettingsKey()
        // Handle different image types
        if let urlString = page.imageURL, let url = URL(string: urlString) {
            // For URL-based images, remove from both memory and disk cache
            if let currentImageRequest = currentImageRequest {
                ImagePipeline.shared.cache.removeCachedImage(for: currentImageRequest)
            }

            // Also try to remove the basic URL request from cache
            let basicRequest = ImageRequest(url: url)
            ImagePipeline.shared.cache.removeCachedImage(for: basicRequest)

        } else if page.base64 != nil {
            // For base64 images, remove using the page key
            let fullKey = "\(page.key)-\(settingsKey)"
            let request = ImageRequest(id: fullKey, data: { Data() })
            ImagePipeline.shared.cache.removeCachedImage(for: request)

        } else if let zipURL = page.zipURL, let url = URL(string: zipURL), let filePath = page.imageURL {
            // For zip-based images, remove using the generated key
            var hasher = Hasher()
            hasher.combine(url)
            hasher.combine(filePath)
            let key = String(hasher.finalize())
            let fullKey = "\(key)-\(settingsKey)"
            let request = ImageRequest(id: fullKey, data: { Data() })
            ImagePipeline.shared.cache.removeCachedImage(for: request)
        }
    }
}
