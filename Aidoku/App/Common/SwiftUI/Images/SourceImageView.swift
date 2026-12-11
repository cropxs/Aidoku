//
//  SourceImageView.swift
//  Aidoku
//
//  Created by Skitty on 4/26/25.
//

import AidokuRunner
import Nuke
import SwiftUI

@MainActor
struct SourceImageView: View {
    var source: AidokuRunner.Source?

    let imageUrl: String
    var width: CGFloat?
    var height: CGFloat?
    var downsampleWidth: CGFloat?
    var contentMode: ContentMode = .fill
    var placeholder = "MangaPlaceholder"

    @State private var imageContainer: ImageContainer?
    @State private var loadedKey: String?

    init(
        source: AidokuRunner.Source? = nil,
        imageUrl: String,
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        downsampleWidth: CGFloat? = nil,
        contentMode: ContentMode = .fill,
        placeholder: String = "MangaPlaceholder"
    ) {
        self.source = source
        self.imageUrl = imageUrl
        self.width = width
        self.height = height
        self.downsampleWidth = downsampleWidth
        self.contentMode = contentMode
        self.placeholder = placeholder

        let normalizedWidth = Self.normalizeWidth(downsampleWidth)
        let key = Self.makeLoadKey(
            imageUrl: imageUrl,
            sourceKey: source?.key,
            downsampleWidth: normalizedWidth
        )
        if let cached = Self.cachedMemoryImage(
            imageUrl: imageUrl,
            source: source,
            downsampleWidth: normalizedWidth
        ) {
            _imageContainer = State(initialValue: cached)
            _loadedKey = State(initialValue: key)
        } else {
            _imageContainer = State(initialValue: nil)
            _loadedKey = State(initialValue: nil)
        }
    }

    private var normalizedDownsampleWidth: CGFloat? {
        Self.normalizeWidth(downsampleWidth)
    }

    private var loadKey: String {
        Self.makeLoadKey(
            imageUrl: imageUrl,
            sourceKey: source?.key,
            downsampleWidth: normalizedDownsampleWidth
        )
    }

    var body: some View {
        Group {
            if let container = imageContainer, container.type == .gif, let data = container.data {
                GIFImage(
                    data: data,
                    contentMode: contentMode
                )
                .frame(width: width, height: height)
            } else if let container = imageContainer {
                Image(uiImage: container.image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: width, height: height)
            } else {
                Image(placeholder)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: width, height: height)
            }
        }
        .task(id: loadKey) {
            await loadImage(for: loadKey)
        }
    }

    private func loadImage(for key: String) async {
        // Already displaying this exact cover; never reload or flicker on parent re-renders.
        if loadedKey == key, imageContainer != nil {
            return
        }

        let trimmedUrl = imageUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty, let parsedUrl = URL(string: trimmedUrl) else {
            imageContainer = nil
            loadedKey = nil
            return
        }

        let targetWidth = normalizedDownsampleWidth
        let processors = Self.makeProcessors(source: source, downsampleWidth: targetWidth)
        let fileUrl = parsedUrl.toAidokuFileUrl()
        let directUrl = fileUrl ?? parsedUrl
        let processesCovers = source?.features.processesCovers ?? false

        let directRequest = ImageRequest(
            urlRequest: URLRequest(url: directUrl),
            processors: processors,
            userInfo: [.processesKey: processesCovers]
        )

        if let cached = ImagePipeline.shared.cache.cachedImage(for: directRequest, caches: [.memory]) {
            imageContainer = cached
            loadedKey = key
            return
        }

        // Only clear an existing image when switching to a genuinely different cover URL
        // (e.g. a recycled list row), never when re-evaluating the same cover.
        if loadedKey != nil, loadedKey != key {
            imageContainer = nil
            loadedKey = nil
        }

        var urlRequest = URLRequest(url: directUrl)
        let hasDiskCache = ImagePipeline.shared.cache.containsData(for: directRequest)
        if !hasDiskCache, fileUrl == nil, !directUrl.isFileURL, let source {
            urlRequest = await source.getModifiedImageRequest(url: directUrl, context: nil)
            guard !Task.isCancelled else { return }
        }

        let request = ImageRequest(
            urlRequest: urlRequest,
            processors: processors,
            userInfo: [.processesKey: processesCovers]
        )

        if let cached = ImagePipeline.shared.cache.cachedImage(for: request, caches: [.memory]) {
            imageContainer = cached
            loadedKey = key
            return
        }

        // Retry a failed remote cover fetch up to 3 times, 5 seconds apart.
        // Local covers (aidoku-image://, file URLs) are not retried.
        let maxAttempts = trimmedUrl.hasPrefix("http") ? 4 : 1
        for attempt in 0..<maxAttempts {
            guard !Task.isCancelled else { return }
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
            }
            do {
                let response = try await ImagePipeline.shared.imageTask(with: request).response
                guard !Task.isCancelled else { return }
                imageContainer = response.container
                loadedKey = key
                return
            } catch {
                if Task.isCancelled {
                    return
                }
            }
        }
    }

    private static func normalizeWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width > 0 else { return nil }
        return ceil(width)
    }

    private static func makeLoadKey(
        imageUrl: String,
        sourceKey: String?,
        downsampleWidth: CGFloat?
    ) -> String {
        let widthKey = downsampleWidth.map { Int($0) } ?? 0
        return "\(imageUrl)|\(sourceKey ?? "")|\(widthKey)"
    }

    private static func makeProcessors(
        source: AidokuRunner.Source?,
        downsampleWidth: CGFloat?
    ) -> [ImageProcessing] {
        var processors: [ImageProcessing] = []
        if let downsampleWidth, downsampleWidth > 0 {
            processors.append(DownsampleProcessor(width: downsampleWidth))
        }
        if let source, source.features.processesCovers {
            processors.append(CoverInterceptorProcessor(source: source))
        }
        return processors
    }

    private static func cachedMemoryImage(
        imageUrl: String,
        source: AidokuRunner.Source?,
        downsampleWidth: CGFloat?
    ) -> ImageContainer? {
        let trimmed = imageUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsedUrl = URL(string: trimmed) else {
            return nil
        }
        let targetUrl = parsedUrl.toAidokuFileUrl() ?? parsedUrl
        let request = ImageRequest(
            urlRequest: URLRequest(url: targetUrl),
            processors: makeProcessors(source: source, downsampleWidth: downsampleWidth),
            userInfo: [.processesKey: source?.features.processesCovers ?? false]
        )
        return ImagePipeline.shared.cache.cachedImage(for: request, caches: [.memory])
    }
}
