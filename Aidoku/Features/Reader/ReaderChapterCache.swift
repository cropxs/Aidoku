//
//  ReaderChapterCache.swift
//  Aidoku
//
//  Isolated, session-scoped two-tier reader page cache:
//  - Disk tier: per-chapter raw image bytes under Caches/ReaderChapterCache/<session>/<chapter>/
//  - Memory tier: bounded decoded image cache separate from Nuke's cover cache
//

import AidokuRunner
import CryptoKit
import Foundation
import Nuke
import UIKit

struct ReaderCachedPagePayload: Sendable {
    let data: Data
    let statusCode: Int
    let responseHeaders: [String: String]
    let requestURL: String?
    let requestHeaders: [String: String]
}

struct ReaderDecodedPage: @unchecked Sendable {
    let image: UIImage
    let gifData: Data?
    let pixelCost: Int

    static func estimatePixelCost(for image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(cgImage.bytesPerRow * cgImage.height, 1)
        }
        let scale = max(image.scale, 1)
        let width = max(Int(ceil(image.size.width * scale)), 1)
        let height = max(Int(ceil(image.size.height * scale)), 1)
        return width * height * 4
    }
}

private final class ReaderDecodedPageBox: NSObject {
    let value: ReaderDecodedPage

    init(_ value: ReaderDecodedPage) {
        self.value = value
    }
}

private struct ReaderCachedPageMetadata: Codable, Sendable {
    let statusCode: Int
    let responseHeaders: [String: String]
    let requestURL: String?
    let requestHeaders: [String: String]
}

final class ReaderChapterCache: @unchecked Sendable {
    private static let rootDirectory = FileManager.default.cachesDirectory
        .appendingPathComponent("ReaderChapterCache", isDirectory: true)

    private let sessionDirectory: URL
    private let lock = NSLock()
    private let diskQueue = DispatchQueue(label: "aidoku.reader.chapter-cache.disk", qos: .utility)

    private let memoryCache: NSCache<NSString, ReaderDecodedPageBox> = {
        let cache = NSCache<NSString, ReaderDecodedPageBox>()
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 40
        return cache
    }()

    private var memoryKeysByChapter: [String: Set<String>] = [:]
    private var diskKeysByChapter: [String: Set<String>] = [:]
    private var chapterFolderNames: [String: String] = [:]
    private var chapterEpochs: [String: Int] = [:]
    private var globalEpoch = 0

    init() {
        sessionDirectory = Self.rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        sessionDirectory.createDirectory()
    }

    static func removeAllSessions() {
        rootDirectory.removeItem()
    }

    // MARK: - Memory Tier

    func decodedMemoryCacheKey(chapterKey: String, pageKey: String, widthBucket: Int) -> String {
        let settingsKey = ImageProcessingSettingsKey.getProcessorSettingsKey()
        return "\(chapterKey)|\(pageKey)|\(widthBucket)|\(settingsKey)"
    }

    func cachedDecodedPage(chapterKey: String, cacheKey: String) -> ReaderDecodedPage? {
        lock.lock()
        let box = memoryCache.object(forKey: cacheKey as NSString)
        lock.unlock()
        return box?.value
    }

    func storeDecodedPage(_ page: ReaderDecodedPage, chapterKey: String, cacheKey: String) {
        lock.lock()
        memoryCache.setObject(ReaderDecodedPageBox(page), forKey: cacheKey as NSString, cost: page.pixelCost)
        memoryKeysByChapter[chapterKey, default: []].insert(cacheKey)
        lock.unlock()
    }

    func clearMemoryCache() {
        lock.lock()
        memoryCache.removeAllObjects()
        memoryKeysByChapter.removeAll()
        lock.unlock()
    }

    // MARK: - Disk Tier

    func hasCachedPayload(chapterKey: String, pageKey: String) -> Bool {
        lock.lock()
        let hasKey = diskKeysByChapter[chapterKey]?.contains(pageKey) == true
        lock.unlock()
        return hasKey
    }

    func cachedPayload(chapterKey: String, pageKey: String) async -> ReaderCachedPagePayload? {
        guard hasCachedPayload(chapterKey: chapterKey, pageKey: pageKey) else { return nil }
        let (dataURL, metaURL) = fileURLs(chapterKey: chapterKey, pageKey: pageKey)

        return await Task.detached(priority: .userInitiated) { [weak self] () -> ReaderCachedPagePayload? in
            guard let data = try? Data(contentsOf: dataURL) else {
                self?.removeDiskIndexEntry(chapterKey: chapterKey, pageKey: pageKey)
                return nil
            }
            if
                let metaData = try? Data(contentsOf: metaURL),
                let meta = try? JSONDecoder().decode(ReaderCachedPageMetadata.self, from: metaData)
            {
                return ReaderCachedPagePayload(
                    data: data,
                    statusCode: meta.statusCode,
                    responseHeaders: meta.responseHeaders,
                    requestURL: meta.requestURL,
                    requestHeaders: meta.requestHeaders
                )
            }
            return ReaderCachedPagePayload(
                data: data,
                statusCode: 200,
                responseHeaders: [:],
                requestURL: nil,
                requestHeaders: [:]
            )
        }.value
    }

    func storePayload(
        _ payload: ReaderCachedPagePayload,
        chapterKey: String,
        pageKey: String,
        saveMetadata: Bool
    ) async {
        lock.lock()
        let startGlobalEpoch = globalEpoch
        let startChapterEpoch = chapterEpochs[chapterKey] ?? 0
        lock.unlock()

        let (dataURL, metaURL) = fileURLs(chapterKey: chapterKey, pageKey: pageKey)
        let chapterDir = dataURL.deletingLastPathComponent()

        let didWrite: Bool = await Task.detached(priority: .utility) { [weak self] in
            guard let self, self.isEpochValid(chapterKey: chapterKey, global: startGlobalEpoch, chapter: startChapterEpoch) else {
                return false
            }
            chapterDir.createDirectory()
            do {
                try payload.data.write(to: dataURL, options: .atomic)
                if saveMetadata {
                    let meta = ReaderCachedPageMetadata(
                        statusCode: payload.statusCode,
                        responseHeaders: payload.responseHeaders,
                        requestURL: payload.requestURL,
                        requestHeaders: payload.requestHeaders
                    )
                    if let encoded = try? JSONEncoder().encode(meta) {
                        try? encoded.write(to: metaURL, options: .atomic)
                    }
                }
                return true
            } catch {
                return false
            }
        }.value

        guard didWrite else { return }
        lock.lock()
        let stillValid = globalEpoch == startGlobalEpoch && (chapterEpochs[chapterKey] ?? 0) == startChapterEpoch
        if stillValid {
            diskKeysByChapter[chapterKey, default: []].insert(pageKey)
        }
        lock.unlock()
        if !stillValid {
            diskQueue.async {
                dataURL.removeItem()
                metaURL.removeItem()
            }
        }
    }

    func removePage(chapterKey: String, pageKey: String) {
        let (dataURL, metaURL) = fileURLs(chapterKey: chapterKey, pageKey: pageKey)
        let pageMarker = "|\(pageKey)|"

        lock.lock()
        diskKeysByChapter[chapterKey]?.remove(pageKey)
        if let chapterKeys = memoryKeysByChapter[chapterKey] {
            var remaining = chapterKeys
            for key in chapterKeys where key.contains(pageMarker) {
                memoryCache.removeObject(forKey: key as NSString)
                remaining.remove(key)
            }
            memoryKeysByChapter[chapterKey] = remaining
        }
        lock.unlock()

        diskQueue.async {
            dataURL.removeItem()
            metaURL.removeItem()
        }
    }

    func clearChapter(_ chapterKey: String) {
        lock.lock()
        chapterEpochs[chapterKey, default: 0] += 1
        let folderName = chapterFolderNames.removeValue(forKey: chapterKey)
        diskKeysByChapter.removeValue(forKey: chapterKey)
        if let memoryKeys = memoryKeysByChapter.removeValue(forKey: chapterKey) {
            for key in memoryKeys {
                memoryCache.removeObject(forKey: key as NSString)
            }
        }
        lock.unlock()

        let folder = folderName ?? Self.hashedFilename(for: chapterKey)
        let chapterDir = sessionDirectory.appendingPathComponent(folder, isDirectory: true)
        diskQueue.async {
            chapterDir.removeItem()
        }
    }

    func clearAll() {
        lock.lock()
        globalEpoch += 1
        memoryCache.removeAllObjects()
        memoryKeysByChapter.removeAll()
        diskKeysByChapter.removeAll()
        chapterFolderNames.removeAll()
        chapterEpochs.removeAll()
        lock.unlock()

        let dir = sessionDirectory
        diskQueue.async {
            dir.removeItem()
        }
    }

    // MARK: - Helpers

    private func isEpochValid(chapterKey: String, global: Int, chapter: Int) -> Bool {
        lock.lock()
        let valid = globalEpoch == global && (chapterEpochs[chapterKey] ?? 0) == chapter
        lock.unlock()
        return valid
    }

    private func removeDiskIndexEntry(chapterKey: String, pageKey: String) {
        lock.lock()
        diskKeysByChapter[chapterKey]?.remove(pageKey)
        lock.unlock()
    }

    private func fileURLs(chapterKey: String, pageKey: String) -> (URL, URL) {
        lock.lock()
        let chapterFolder: String
        if let existing = chapterFolderNames[chapterKey] {
            chapterFolder = existing
        } else {
            let computed = Self.hashedFilename(for: chapterKey)
            chapterFolderNames[chapterKey] = computed
            chapterFolder = computed
        }
        lock.unlock()

        let pageName = Self.hashedFilename(for: pageKey)
        let dir = sessionDirectory.appendingPathComponent(chapterFolder, isDirectory: true)
        return (
            dir.appendingPathComponent("\(pageName).bin"),
            dir.appendingPathComponent("\(pageName).meta")
        )
    }

    private static func hashedFilename(for value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Decoding & Processing

enum ReaderPageDecoder {
    enum DecodeError: Error {
        case invalidImageData
    }

    static func isGIFData(_ data: Data) -> Bool {
        guard data.count >= 6 else { return false }
        let bytes = [UInt8](data.prefix(6))
        // "GIF87a" or "GIF89a"
        return bytes[0] == 0x47
            && bytes[1] == 0x49
            && bytes[2] == 0x46
            && bytes[3] == 0x38
            && (bytes[4] == 0x37 || bytes[4] == 0x39)
            && bytes[5] == 0x61
    }

    static func decode(
        payload: ReaderCachedPagePayload,
        url: URL,
        source: AidokuRunner.Source?,
        pageContext: PageContext?,
        pageWidth: CGFloat,
        displayScale: CGFloat,
        prepareForWebtoon: Bool
    ) async throws -> ReaderDecodedPage {
        let shouldCropBorders = UserDefaults.standard.bool(forKey: "Reader.cropBorders")
        let shouldDownsample = UserDefaults.standard.bool(forKey: "Reader.downsampleImages") && pageWidth > 0
        let shouldUpscale = UserDefaults.standard.bool(forKey: "Reader.upscaleImages")
        let usePageProcessor = source?.features.processesPages == true && !url.isFileURL

        if usePageProcessor, let source {
            var urlRequest = URLRequest(url: payload.requestURL.flatMap(URL.init(string:)) ?? url)
            for (header, value) in payload.requestHeaders {
                urlRequest.setValue(value, forHTTPHeaderField: header)
            }
            let imageRequest = ImageRequest(
                urlRequest: urlRequest,
                userInfo: [.processesKey: true]
            )
            let urlResponse = HTTPURLResponse(
                url: urlRequest.url ?? url,
                statusCode: payload.statusCode,
                httpVersion: nil,
                headerFields: payload.responseHeaders
            )
            let baseImage = UIImage(data: payload.data) ?? .mangaPlaceholder
            let container = Nuke.ImageContainer(image: baseImage, data: payload.data)
            let context = ImageProcessingContext(
                request: imageRequest,
                response: ImageResponse(container: container, request: imageRequest, urlResponse: urlResponse),
                isCompleted: true
            )
            let processor = PageInterceptorProcessor(source: source, pageContext: pageContext)
            let output = try await processor.processAsync(container, context: context)
            guard let interceptedImage = output?.image ?? UIImage(data: payload.data) else {
                throw DecodeError.invalidImageData
            }
            return await Task.detached(priority: .userInitiated) {
                finalizeDecodedImage(
                    interceptedImage,
                    gifData: nil,
                    shouldCropBorders: shouldCropBorders,
                    shouldDownsample: shouldDownsample,
                    shouldUpscale: shouldUpscale,
                    pageWidth: pageWidth,
                    displayScale: displayScale,
                    prepareForWebtoon: prepareForWebtoon
                )
            }.value
        }

        return try await Task.detached(priority: .userInitiated) {
            guard let rawImage = UIImage(data: payload.data) else {
                throw DecodeError.invalidImageData
            }
            let gifData = isGIFData(payload.data) ? payload.data : nil
            return finalizeDecodedImage(
                rawImage,
                gifData: gifData,
                shouldCropBorders: shouldCropBorders,
                shouldDownsample: shouldDownsample,
                shouldUpscale: shouldUpscale,
                pageWidth: pageWidth,
                displayScale: displayScale,
                prepareForWebtoon: prepareForWebtoon
            )
        }.value
    }

    static func decodeLocalFile(
        url: URL,
        pageWidth: CGFloat,
        displayScale: CGFloat,
        prepareForWebtoon: Bool
    ) async throws -> ReaderDecodedPage {
        let shouldCropBorders = UserDefaults.standard.bool(forKey: "Reader.cropBorders")
        let shouldDownsample = UserDefaults.standard.bool(forKey: "Reader.downsampleImages") && pageWidth > 0
        let shouldUpscale = UserDefaults.standard.bool(forKey: "Reader.upscaleImages")

        return try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            guard let rawImage = UIImage(data: data) else {
                throw DecodeError.invalidImageData
            }
            let gifData = isGIFData(data) ? data : nil
            return finalizeDecodedImage(
                rawImage,
                gifData: gifData,
                shouldCropBorders: shouldCropBorders,
                shouldDownsample: shouldDownsample,
                shouldUpscale: shouldUpscale,
                pageWidth: pageWidth,
                displayScale: displayScale,
                prepareForWebtoon: prepareForWebtoon
            )
        }.value
    }

    static func decodeWithInterceptorWithoutImage(
        url: URL,
        source: AidokuRunner.Source,
        pageContext: PageContext?,
        pageWidth: CGFloat,
        displayScale: CGFloat,
        prepareForWebtoon: Bool
    ) async -> ReaderDecodedPage? {
        guard source.features.processesPages, !url.isFileURL else { return nil }
        let modifiedRequest = await ReaderNetworkRecovery.withTimeout(nanoseconds: 15_000_000_000) {
            await source.getModifiedImageRequest(url: url, context: pageContext)
        } ?? URLRequest(url: url)

        let imageRequest = ImageRequest(urlRequest: modifiedRequest, userInfo: [.processesKey: true])
        let processor = PageInterceptorProcessor(source: source, pageContext: pageContext)
        let shouldCropBorders = UserDefaults.standard.bool(forKey: "Reader.cropBorders")
        let shouldDownsample = UserDefaults.standard.bool(forKey: "Reader.downsampleImages") && pageWidth > 0
        let shouldUpscale = UserDefaults.standard.bool(forKey: "Reader.upscaleImages")

        return await Task.detached(priority: .userInitiated) {
            guard let container = try? processor.processWithoutImage(request: imageRequest) else {
                return nil
            }
            return finalizeDecodedImage(
                container.image,
                gifData: container.type == .gif ? container.data : nil,
                shouldCropBorders: shouldCropBorders,
                shouldDownsample: shouldDownsample,
                shouldUpscale: shouldUpscale,
                pageWidth: pageWidth,
                displayScale: displayScale,
                prepareForWebtoon: prepareForWebtoon
            )
        }.value
    }

    private static func finalizeDecodedImage(
        _ rawImage: UIImage,
        gifData: Data?,
        shouldCropBorders: Bool,
        shouldDownsample: Bool,
        shouldUpscale: Bool,
        pageWidth: CGFloat,
        displayScale: CGFloat,
        prepareForWebtoon: Bool
    ) -> ReaderDecodedPage {
        var image = rawImage
        let isGIF = gifData != nil

        if !isGIF {
            if shouldCropBorders, let cropped = CropBordersProcessor().process(image) {
                image = cropped
            }
            if shouldDownsample, let downsampled = DownsampleProcessor(width: pageWidth, scaleFactor: displayScale).process(image) {
                image = downsampled
            } else if shouldUpscale, let upscaled = UpscaleProcessor().process(image) {
                image = upscaled
            }

            if prepareForWebtoon {
                image = prepareWebtoonTexture(image, pageWidth: pageWidth, displayScale: displayScale)
            } else {
                let imageScale = max(image.scale, 1)
                let pixels = image.size.width * imageScale * image.size.height * imageScale
                if pixels <= 16_000_000 {
                    image = image.preparingForDisplay() ?? image
                }
            }
        }

        return ReaderDecodedPage(
            image: image,
            gifData: gifData,
            pixelCost: ReaderDecodedPage.estimatePixelCost(for: image)
        )
    }

    private static func prepareWebtoonTexture(
        _ rawImage: UIImage,
        pageWidth: CGFloat,
        displayScale: CGFloat
    ) -> UIImage {
        guard rawImage.size.width > 0, rawImage.size.height > 0 else { return rawImage }

        let imageScale = max(rawImage.scale, 1)
        let pixelWidth = rawImage.size.width * imageScale
        let pixelHeight = rawImage.size.height * imageScale
        guard pixelWidth > 0, pixelHeight > 0 else { return rawImage }

        let maxPixelWidth = pageWidth > 0 ? max(ceil(pageWidth * displayScale * 2), 1800) : 2400
        let maxPixelHeight: CGFloat = 8192
        let downscale = min(maxPixelWidth / pixelWidth, maxPixelHeight / pixelHeight)

        if downscale < 1 {
            let targetPixelSize = CGSize(
                width: max(1, floor(pixelWidth * downscale)),
                height: max(1, floor(pixelHeight * downscale))
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let rendered = UIGraphicsImageRenderer(size: targetPixelSize, format: format).image { _ in
                rawImage.draw(in: CGRect(origin: .zero, size: targetPixelSize))
            }
            if rendered.cgImage != nil {
                return rendered.preparingForDisplay() ?? rendered
            }
            return rawImage
        }

        if pixelWidth * pixelHeight <= 16_000_000 {
            return rawImage.preparingForDisplay() ?? rawImage
        }
        return rawImage
    }
}
