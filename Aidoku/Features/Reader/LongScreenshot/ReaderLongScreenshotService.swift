//
//  ReaderLongScreenshotService.swift
//  Aidoku
//
//  Stitches manually captured scroll slices or flipped pages into aligned,
//  gapless high-resolution manga screenshots.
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

enum ReaderLongScreenshotItemContent {
    case page(Page)
    case transition(upperLabel: String, upperTitle: String, lowerLabel: String, lowerTitle: String)
}

struct ReaderLongScreenshotSlice: Identifiable {
    let id: String
    let content: ReaderLongScreenshotItemContent
    let topFraction: CGFloat
    let bottomFraction: CGFloat

    init(
        id: String,
        content: ReaderLongScreenshotItemContent,
        topFraction: CGFloat = 0,
        bottomFraction: CGFloat = 1
    ) {
        self.id = id
        self.content = content
        self.topFraction = min(max(topFraction, 0), 1)
        self.bottomFraction = min(max(bottomFraction, 0), 1)
    }
}

struct ReaderLongScreenshotResult: @unchecked Sendable {
    let images: [UIImage]
    let totalSlices: Int
}

enum ReaderLongScreenshotError: LocalizedError {
    case noImagePages
    case pageLoadFailed(Int)
    case stitchFailed

    var errorDescription: String? {
        switch self {
            case .noImagePages:
                NSLocalizedString("LONG_SCREENSHOT_NO_IMAGE_PAGES")
            case let .pageLoadFailed(pageNumber):
                String(format: NSLocalizedString("LONG_SCREENSHOT_PAGE_FAILED_FORMAT"), pageNumber)
            case .stitchFailed:
                NSLocalizedString("LONG_SCREENSHOT_STITCH_FAILED")
        }
    }
}

enum ReaderLongScreenshotService {
    /// Safety threshold per output image so very long manual captures chunk cleanly
    /// at slice boundaries without triggering iOS memory pressure or social-app blurring.
    static let maxSingleImageHeightPixels = 18_000

    private struct PreparedSlice: @unchecked Sendable {
        let image: UIImage
        let topFraction: CGFloat
        let bottomFraction: CGFloat
        let pixelWidth: CGFloat
        let croppedPixelHeight: CGFloat
    }

    @MainActor
    static func generateLongScreenshot(
        slices: [ReaderLongScreenshotSlice],
        source: AidokuRunner.Source?,
        temporaryPageStore: ReaderTemporaryPageStore,
        quality: ReaderLongScreenshotQuality,
        cropBorders: Bool,
        pageSpacing: CGFloat,
        backgroundColor: UIColor,
        textColor: UIColor,
        secondaryTextColor: UIColor,
        onProgress: @MainActor @Sendable (Int, Int) -> Void
    ) async throws -> ReaderLongScreenshotResult {
        let validSlices = slices.filter { $0.bottomFraction - $0.topFraction > 0.005 }
        guard !validSlices.isEmpty else {
            throw ReaderLongScreenshotError.noImagePages
        }

        var prepared: [PreparedSlice] = []
        prepared.reserveCapacity(validSlices.count)
        let total = validSlices.count
        var pageOrdinal = 0

        for (index, slice) in validSlices.enumerated() {
            try Task.checkCancellation()
            let sliceImage: UIImage
            switch slice.content {
                case let .page(page):
                    pageOrdinal += 1
                    sliceImage = try await loadPageImageWithRetry(
                        page: page,
                        pageNumber: page.index > 0 ? page.index + 1 : pageOrdinal,
                        source: source,
                        temporaryPageStore: temporaryPageStore,
                        cropBorders: cropBorders
                    )
                case let .transition(upperLabel, upperTitle, lowerLabel, lowerTitle):
                    sliceImage = renderTransitionCardImage(
                        upperLabel: upperLabel,
                        upperTitle: upperTitle,
                        lowerLabel: lowerLabel,
                        lowerTitle: lowerTitle,
                        width: CGFloat(quality.maxWidthPixels),
                        backgroundColor: backgroundColor,
                        textColor: textColor,
                        secondaryTextColor: secondaryTextColor
                    )
            }

            let pxW = max(sliceImage.size.width * sliceImage.scale, 1)
            let pxH = max(sliceImage.size.height * sliceImage.scale, 1)
            let croppedFraction = max(slice.bottomFraction - slice.topFraction, 0.01)
            prepared.append(
                PreparedSlice(
                    image: sliceImage,
                    topFraction: slice.topFraction,
                    bottomFraction: slice.bottomFraction,
                    pixelWidth: pxW,
                    croppedPixelHeight: pxH * croppedFraction
                )
            )
            await onProgress(index + 1, total)
        }

        let images = try await Task.detached(priority: .userInitiated) {
            try stitchPreparedSlices(
                prepared,
                maxTargetWidth: quality.maxWidthPixels,
                pageSpacing: pageSpacing,
                backgroundColor: backgroundColor
            )
        }.value

        return ReaderLongScreenshotResult(images: images, totalSlices: prepared.count)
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

    private static func renderTransitionCardImage(
        upperLabel: String,
        upperTitle: String,
        lowerLabel: String,
        lowerTitle: String,
        width: CGFloat,
        backgroundColor: UIColor,
        textColor: UIColor,
        secondaryTextColor: UIColor
    ) -> UIImage {
        let height = max(round(width * 0.48), 360)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            backgroundColor.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail

            let labelFont = UIFont.systemFont(ofSize: max(width * 0.032, 24), weight: .semibold)
            let titleFont = UIFont.systemFont(ofSize: max(width * 0.028, 21), weight: .regular)

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: labelFont,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ]
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: secondaryTextColor,
                .paragraphStyle: paragraph
            ]

            let padX = width * 0.1
            let contentWidth = width - padX * 2
            let centerY = height / 2

            let topLabelRect = CGRect(x: padX, y: centerY - 110, width: contentWidth, height: 34)
            let topTitleRect = CGRect(x: padX, y: centerY - 72, width: contentWidth, height: 42)
            let bottomLabelRect = CGRect(x: padX, y: centerY + 12, width: contentWidth, height: 34)
            let bottomTitleRect = CGRect(x: padX, y: centerY + 50, width: contentWidth, height: 42)

            (upperLabel as NSString).draw(in: topLabelRect, withAttributes: labelAttrs)
            (upperTitle as NSString).draw(in: topTitleRect, withAttributes: titleAttrs)
            (lowerLabel as NSString).draw(in: bottomLabelRect, withAttributes: labelAttrs)
            (lowerTitle as NSString).draw(in: bottomTitleRect, withAttributes: titleAttrs)
        }
    }

    private static func stitchPreparedSlices(
        _ slices: [PreparedSlice],
        maxTargetWidth: Int,
        pageSpacing: CGFloat,
        backgroundColor: UIColor
    ) throws -> [UIImage] {
        guard !slices.isEmpty else {
            throw ReaderLongScreenshotError.stitchFailed
        }

        let widestPixelWidth = slices.map { Int($0.pixelWidth.rounded()) }.max() ?? 1080
        let targetWidth = min(max(widestPixelWidth, 720), maxTargetWidth)
        let spacingPx = Int(max(0, pageSpacing).rounded())

        struct PlannedSlice {
            let slice: PreparedSlice
            let drawHeight: Int
        }

        let planned: [PlannedSlice] = slices.map { slice in
            let height = max(1, Int((slice.croppedPixelHeight * CGFloat(targetWidth) / slice.pixelWidth).rounded()))
            return PlannedSlice(slice: slice, drawHeight: height)
        }

        var chunks: [[PlannedSlice]] = []
        var currentChunk: [PlannedSlice] = []
        var currentHeight = 0

        for item in planned {
            let addedSpacing = currentChunk.isEmpty ? 0 : spacingPx
            if !currentChunk.isEmpty && currentHeight + addedSpacing + item.drawHeight > maxSingleImageHeightPixels {
                chunks.append(currentChunk)
                currentChunk = [item]
                currentHeight = item.drawHeight
            } else {
                currentChunk.append(item)
                currentHeight += addedSpacing + item.drawHeight
            }
        }
        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }

        return chunks.map { chunk in
            let chunkHeight = chunk.reduce(0) { $0 + $1.drawHeight } + max(0, chunk.count - 1) * spacingPx
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true

            let canvasSize = CGSize(width: targetWidth, height: chunkHeight)
            return UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
                backgroundColor.setFill()
                context.fill(CGRect(origin: .zero, size: canvasSize))

                var currentY = 0
                for (idx, item) in chunk.enumerated() {
                    autoreleasepool {
                        let cropped = cropImage(
                            item.slice.image,
                            topFraction: item.slice.topFraction,
                            bottomFraction: item.slice.bottomFraction
                        )
                        cropped.draw(in: CGRect(x: 0, y: currentY, width: targetWidth, height: item.drawHeight))
                        currentY += item.drawHeight
                        if idx < chunk.count - 1 {
                            currentY += spacingPx
                        }
                    }
                }
            }
        }
    }

    private static func cropImage(
        _ image: UIImage,
        topFraction: CGFloat,
        bottomFraction: CGFloat
    ) -> UIImage {
        let isFullImage = topFraction <= 0.001 && bottomFraction >= 0.999
        guard !isFullImage else { return image }

        let normalizedTop = min(max(topFraction, 0), 0.99)
        let normalizedBottom = max(normalizedTop + 0.01, min(bottomFraction, 1))

        if let cgImage = image.cgImage {
            let width = cgImage.width
            let height = cgImage.height
            let cropY = Int((CGFloat(height) * normalizedTop).rounded())
            let cropBottom = Int((CGFloat(height) * normalizedBottom).rounded())
            let cropHeight = max(1, min(height - cropY, cropBottom - cropY))
            let rect = CGRect(x: 0, y: cropY, width: width, height: cropHeight)
            if let sliced = cgImage.cropping(to: rect) {
                return UIImage(cgImage: sliced, scale: image.scale, orientation: image.imageOrientation)
            }
        }

        let targetSize = CGSize(
            width: image.size.width,
            height: max(1, image.size.height * (normalizedBottom - normalizedTop))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(at: CGPoint(x: 0, y: -image.size.height * normalizedTop))
        }
    }
}
