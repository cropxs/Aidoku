//
//  ReaderLongScreenshotService.swift
//  Aidoku
//
//  Loads exact page images for a chosen page range (up to 5 pages) and stitches them
//  into a single aligned image without scrolling capture overlap misalignment.
//

import AidokuRunner
import Nuke
import UIKit

enum ReaderLongScreenshotQuality: String, CaseIterable, Identifiable {
    case standard
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
            case .standard: NSLocalizedString("LONG_SCREENSHOT_QUALITY_STANDARD")
            case .high: NSLocalizedString("LONG_SCREENSHOT_QUALITY_HIGH")
        }
    }

    var maxWidthPixels: Int {
        switch self {
            case .standard: 1080
            case .high: 1600
        }
    }
}

enum ReaderLongScreenshotError: LocalizedError {
    case noImagePages
    case invalidRange
    case pageLoadFailed(Int)
    case stitchFailed

    var errorDescription: String? {
        switch self {
            case .noImagePages:
                NSLocalizedString("LONG_SCREENSHOT_NO_IMAGE_PAGES")
            case .invalidRange:
                NSLocalizedString("LONG_SCREENSHOT_INVALID_RANGE")
            case let .pageLoadFailed(pageNumber):
                String(format: NSLocalizedString("LONG_SCREENSHOT_PAGE_FAILED_FORMAT"), pageNumber)
            case .stitchFailed:
                NSLocalizedString("LONG_SCREENSHOT_STITCH_FAILED")
        }
    }
}

enum ReaderLongScreenshotService {
    static let maxPageCount = 5

    static func generateLongScreenshot(
        pages: [Page],
        range: ClosedRange<Int>,
        source: AidokuRunner.Source?,
        temporaryPageStore: ReaderTemporaryPageStore,
        quality: ReaderLongScreenshotQuality,
        cropBorders: Bool,
        pageSpacing: CGFloat,
        backgroundColor: UIColor,
        onProgress: @MainActor @Sendable (Int, Int) -> Void
    ) async throws -> UIImage {
        let lowerIndex = range.lowerBound - 1
        let upperIndex = range.upperBound - 1
        guard
            lowerIndex >= 0,
            upperIndex < pages.count,
            lowerIndex <= upperIndex,
            range.count <= maxPageCount
        else {
            throw ReaderLongScreenshotError.invalidRange
        }

        let targetPages = Array(pages[lowerIndex...upperIndex])
        guard targetPages.allSatisfy({ $0.type == .imagePage && !$0.isTextPage }) else {
            throw ReaderLongScreenshotError.noImagePages
        }

        var loadedImages: [UIImage] = []
        loadedImages.reserveCapacity(targetPages.count)
        let total = targetPages.count

        for (offset, page) in targetPages.enumerated() {
            try Task.checkCancellation()
            let displayPageNumber = range.lowerBound + offset
            let image = try await loadPageImageWithRetry(
                page: page,
                pageNumber: displayPageNumber,
                source: source,
                temporaryPageStore: temporaryPageStore,
                cropBorders: cropBorders
            )
            loadedImages.append(image)
            await onProgress(offset + 1, total)
        }

        return try await Task.detached(priority: .userInitiated) {
            try stitchImages(
                loadedImages,
                maxTargetWidth: quality.maxWidthPixels,
                pageSpacing: pageSpacing,
                backgroundColor: backgroundColor
            )
        }.value
    }

    private static func loadPageImageWithRetry(
        page: Page,
        pageNumber: Int,
        source: AidokuRunner.Source?,
        temporaryPageStore: ReaderTemporaryPageStore,
        cropBorders: Bool
    ) async throws -> UIImage {
        if let image = try await loadPageImageOnce(
            page: page,
            source: source,
            temporaryPageStore: temporaryPageStore,
            cropBorders: cropBorders
        ) {
            return image
        }

        // Single automatic retry for transient network failures
        try? await Task.sleep(nanoseconds: 600_000_000)
        try Task.checkCancellation()

        if let retryImage = try await loadPageImageOnce(
            page: page,
            source: source,
            temporaryPageStore: temporaryPageStore,
            cropBorders: cropBorders
        ) {
            return retryImage
        }

        throw ReaderLongScreenshotError.pageLoadFailed(pageNumber)
    }

    private static func loadPageImageOnce(
        page: Page,
        source: AidokuRunner.Source?,
        temporaryPageStore: ReaderTemporaryPageStore,
        cropBorders: Bool
    ) async throws -> UIImage? {
        var processors: [ImageProcessing] = []
        if cropBorders {
            processors.append(CropBordersProcessor())
        }

        if let inMemoryImage = page.image {
            return applyProcessors(processors, to: inMemoryImage)
        }

        if let base64 = page.base64, let data = Data(base64Encoded: base64), let rawImage = UIImage(data: data) {
            return applyProcessors(processors, to: rawImage)
        }

        let targetURL: URL?
        if let zipURLString = page.zipURL, let zipURL = URL(string: zipURLString), let filePath = page.imageURL {
            targetURL = await temporaryPageStore.storeArchiveEntry(from: zipURL, path: filePath)
        } else if let urlString = page.imageURL {
            let parsed = URL(string: urlString)
            targetURL = parsed?.toAidokuFileUrl() ?? parsed
        } else {
            targetURL = nil
        }

        guard let url = targetURL else {
            return nil
        }

        let urlRequest = if !url.isFileURL, let source {
            await source.getModifiedImageRequest(url: url, context: page.context)
        } else {
            URLRequest(url: url)
        }

        var fullProcessors: [ImageProcessing] = []
        var usePageProcessor = false
        if let source, source.features.processesPages, !url.isFileURL {
            fullProcessors.append(PageInterceptorProcessor(source: source, pageContext: page.context))
            usePageProcessor = true
        }
        fullProcessors.append(contentsOf: processors)

        let request = ImageRequest(
            urlRequest: urlRequest,
            processors: fullProcessors,
            userInfo: [.processesKey: usePageProcessor]
        )
        return try? await ImagePipeline.shared.image(for: request)
    }

    private static func applyProcessors(_ processors: [ImageProcessing], to image: UIImage) -> UIImage {
        var result = image
        for processor in processors {
            if let processed = processor.process(result) {
                result = processed
            }
        }
        return result
    }

    private static func stitchImages(
        _ images: [UIImage],
        maxTargetWidth: Int,
        pageSpacing: CGFloat,
        backgroundColor: UIColor
    ) throws -> UIImage {
        guard !images.isEmpty else {
            throw ReaderLongScreenshotError.stitchFailed
        }

        let widestPixelWidth = images
            .map { Int(($0.size.width * $0.scale).rounded()) }
            .max() ?? 1080
        let targetWidth = min(max(widestPixelWidth, 720), maxTargetWidth)
        let spacingPx = Int(max(0, pageSpacing).rounded())

        var drawHeights: [Int] = []
        drawHeights.reserveCapacity(images.count)

        var totalHeight = 0
        for (index, image) in images.enumerated() {
            let pxWidth = max(image.size.width * image.scale, 1)
            let pxHeight = max(image.size.height * image.scale, 1)
            let scaledHeight = max(1, Int((pxHeight * CGFloat(targetWidth) / pxWidth).rounded()))
            drawHeights.append(scaledHeight)
            totalHeight += scaledHeight
            if index < images.count - 1 {
                totalHeight += spacingPx
            }
        }

        guard targetWidth > 0, totalHeight > 0 else {
            throw ReaderLongScreenshotError.stitchFailed
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let canvasSize = CGSize(width: targetWidth, height: totalHeight)
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        return renderer.image { context in
            backgroundColor.setFill()
            context.fill(CGRect(origin: .zero, size: canvasSize))

            var currentY = 0
            for (index, image) in images.enumerated() {
                autoreleasepool {
                    let drawHeight = drawHeights[index]
                    image.draw(in: CGRect(x: 0, y: currentY, width: targetWidth, height: drawHeight))
                    currentY += drawHeight
                    if index < images.count - 1 {
                        currentY += spacingPx
                    }
                }
            }
        }
    }
}
