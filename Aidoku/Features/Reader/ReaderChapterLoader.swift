//
//  ReaderChapterLoader.swift
//  Aidoku
//
//  Sequential full-chapter downloader with a two-lane priority scheduler:
//  - Front / on-demand lane prioritizes the active viewport and next 3 pages.
//  - Background lane sequentially downloads the rest of the chapter to disk only,
//    re-prioritizing immediately when the user scrubs or jumps to another page.
//

import AidokuRunner
import Foundation

enum ReaderChapterLoaderError: Error {
    case invalidURL
    case httpStatus(Int)
    case emptyData
}

private final class ReaderURLSessionFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class ActiveDownload {
        let task: URLSessionDataTask
        let request: URLRequest
        var data = Data()
        var response: URLResponse?
        var expectedLength: Int64 = -1
        var onProgress: (@Sendable (Int64, Int64) -> Void)?
        var continuation: CheckedContinuation<ReaderCachedPagePayload, Error>?
        var timeoutWorkItem: DispatchWorkItem?
        var completed = false

        init(
            task: URLSessionDataTask,
            request: URLRequest,
            onProgress: (@Sendable (Int64, Int64) -> Void)?
        ) {
            self.task = task
            self.request = request
            self.onProgress = onProgress
        }
    }

    private let lock = NSLock()
    private let delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "aidoku.reader.chapter-loader.session"
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    private let timeoutQueue = DispatchQueue(label: "aidoku.reader.chapter-loader.timeout")
    private var session: URLSession!
    private var activeDownloads: [Int: ActiveDownload] = [:]
    private var isInvalidated = false

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        var classes = config.protocolClasses ?? []
        if !classes.contains(where: { $0 == DomainRecorderURLProtocol.self }) {
            classes.insert(DomainRecorderURLProtocol.self, at: 0)
            config.protocolClasses = classes
        }
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }

    func fetch(
        request: URLRequest,
        timeoutSeconds: TimeInterval = 20,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> ReaderCachedPagePayload {
        lock.lock()
        let invalidated = isInvalidated
        let currentSession = session
        lock.unlock()
        guard !invalidated, let currentSession else {
            throw CancellationError()
        }

        let task = currentSession.dataTask(with: request)
        let taskId = task.taskIdentifier
        let download = ActiveDownload(task: task, request: request, onProgress: onProgress)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if isInvalidated || Task.isCancelled {
                    lock.unlock()
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                download.continuation = continuation
                activeDownloads[taskId] = download
                let timeoutWorkItem = DispatchWorkItem { [weak self] in
                    self?.finishDownload(taskId: taskId, result: .failure(ReaderNetworkTimeoutError.timedOut), cancelTask: true)
                }
                download.timeoutWorkItem = timeoutWorkItem
                timeoutQueue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWorkItem)
                lock.unlock()

                task.resume()
            }
        } onCancel: { [weak self] in
            self?.finishDownload(taskId: taskId, result: .failure(CancellationError()), cancelTask: true)
        }
    }

    func resetSession() async {
        lock.lock()
        let currentSession = isInvalidated ? nil : session
        lock.unlock()
        guard let currentSession else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            currentSession.reset {
                continuation.resume()
            }
        }
    }

    func invalidate() {
        lock.lock()
        guard !isInvalidated else {
            lock.unlock()
            return
        }
        isInvalidated = true
        let pending = Array(activeDownloads.values)
        activeDownloads.removeAll()
        let currentSession = session
        lock.unlock()

        for item in pending {
            item.timeoutWorkItem?.cancel()
            item.completed = true
            item.task.cancel()
            item.continuation?.resume(throwing: CancellationError())
            item.continuation = nil
        }
        currentSession?.invalidateAndCancel()
    }

    private func finishDownload(
        taskId: Int,
        result: Result<ReaderCachedPagePayload, Error>,
        cancelTask: Bool
    ) {
        lock.lock()
        guard let download = activeDownloads.removeValue(forKey: taskId), !download.completed else {
            lock.unlock()
            return
        }
        download.completed = true
        let continuation = download.continuation
        download.continuation = nil
        download.timeoutWorkItem?.cancel()
        download.timeoutWorkItem = nil
        lock.unlock()

        if cancelTask {
            download.task.cancel()
        }
        switch result {
            case let .success(payload):
                continuation?.resume(returning: payload)
            case let .failure(error):
                continuation?.resume(throwing: error)
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        if let download = activeDownloads[dataTask.taskIdentifier] {
            download.response = response
            download.expectedLength = response.expectedContentLength
            if response.expectedContentLength > 0, response.expectedContentLength < 50 * 1024 * 1024 {
                download.data.reserveCapacity(Int(response.expectedContentLength))
            }
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var progressCallback: (@Sendable (Int64, Int64) -> Void)?
        var completedBytes: Int64 = 0
        var totalBytes: Int64 = -1

        lock.lock()
        if let download = activeDownloads[dataTask.taskIdentifier], !download.completed {
            download.data.append(data)
            progressCallback = download.onProgress
            completedBytes = Int64(download.data.count)
            totalBytes = download.expectedLength
        }
        lock.unlock()

        if let progressCallback, totalBytes > 0 {
            progressCallback(completedBytes, totalBytes)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        if let error {
            finishDownload(taskId: taskId, result: .failure(error), cancelTask: false)
            return
        }

        lock.lock()
        guard let download = activeDownloads[taskId] else {
            lock.unlock()
            return
        }
        let data = download.data
        let httpResponse = download.response as? HTTPURLResponse
        let requestURL = download.request.url?.absoluteString
        let requestHeaders = download.request.allHTTPHeaderFields ?? [:]
        lock.unlock()

        var responseHeaders: [String: String] = [:]
        if let rawHeaders = httpResponse?.allHeaderFields {
            for (key, value) in rawHeaders {
                if let k = key as? String, let v = value as? String {
                    responseHeaders[k] = v
                }
            }
        }

        let payload = ReaderCachedPagePayload(
            data: data,
            statusCode: httpResponse?.statusCode ?? 200,
            responseHeaders: responseHeaders,
            requestURL: requestURL,
            requestHeaders: requestHeaders
        )
        finishDownload(taskId: taskId, result: .success(payload), cancelTask: false)
    }
}

actor ReaderChapterLoader {
    private struct PageDownloadKey: Hashable, Sendable {
        let chapterKey: String
        let pageKey: String
    }

    private struct ChapterQueue {
        let chapterKey: String
        let pages: [Page]
        let pageIndexByKey: [String: Int]
        let source: AidokuRunner.Source?
        var focusIndex: Int
        var preloadLimit: Int?
        var failedBackgroundKeys: Set<String> = []
    }

    private final class InFlightEntry {
        let key: PageDownloadKey
        let pageIndex: Int
        var isPriority: Bool
        var waiterCount: Int
        var isFinished = false
        var task: Task<ReaderCachedPagePayload, Error>?
        var progressHandlers: [UUID: @Sendable (Int64, Int64) -> Void] = [:]

        init(key: PageDownloadKey, pageIndex: Int, isPriority: Bool, waiterCount: Int) {
            self.key = key
            self.pageIndex = pageIndex
            self.isPriority = isPriority
            self.waiterCount = waiterCount
        }
    }

    let cache: ReaderChapterCache

    private let fetcher = ReaderURLSessionFetcher()
    private var chapters: [String: ChapterQueue] = [:]
    private var activeChapterKey: String?
    private var nextChapterKey: String?
    private var inFlight: [PageDownloadKey: InFlightEntry] = [:]
    private var backgroundPausedUntil: Date = .distantPast
    private var resumePreloadTask: Task<Void, Never>?
    private var isPausedForChapterSwitch = false
    private var isShutDown = false

    private var consecutiveNetworkFailures = 0
    private var lastSessionResetAt: Date = .distantPast

    private static let maxTotalConcurrent = 4
    private static let maxPriorityConcurrent = 3
    private static let maxBackgroundConcurrent = 2
    private static let frontWindowCount = 4
    private static let sessionResetCooldown: TimeInterval = 12

    init(cache: ReaderChapterCache) {
        self.cache = cache
    }

    // MARK: - Chapter Registration & Focus

    func registerChapter(
        chapterKey: String,
        pages: [Page],
        startIndex: Int,
        source: AidokuRunner.Source?
    ) {
        guard !isShutDown else { return }

        let remotePages = pages.filter { Self.isRemoteImagePage($0) }
        var indexByKey: [String: Int] = [:]
        indexByKey.reserveCapacity(remotePages.count)
        for (idx, page) in remotePages.enumerated() {
            indexByKey[page.key] = idx
        }

        let clampedFocus = remotePages.isEmpty ? 0 : min(max(startIndex, 0), remotePages.count - 1)
        chapters[chapterKey] = ChapterQueue(
            chapterKey: chapterKey,
            pages: remotePages,
            pageIndexByKey: indexByKey,
            source: source,
            focusIndex: clampedFocus,
            preloadLimit: nil
        )
        activeChapterKey = chapterKey
        isPausedForChapterSwitch = false
        if nextChapterKey == chapterKey {
            nextChapterKey = nil
        }

        cancelDistantBackgroundDownloads(for: chapterKey, focusIndex: clampedFocus)
        pumpQueue()
    }

    /// Cancels all in-flight image downloads while preserving cached chapter files on disk,
    /// freeing the source interpreter and network slots immediately for a chapter switch.
    func pauseForChapterSwitch() {
        guard !isShutDown else { return }
        isPausedForChapterSwitch = true
        for entry in inFlight.values {
            entry.task?.cancel()
        }
        inFlight.removeAll()
    }

    func resumeAfterChapterSwitch() {
        guard !isShutDown else { return }
        isPausedForChapterSwitch = false
        pumpQueue()
    }

    func registerNextChapterPreview(
        chapterKey: String,
        pages: [Page],
        count: Int,
        source: AidokuRunner.Source?
    ) {
        guard !isShutDown, chapterKey != activeChapterKey else { return }

        let remotePages = pages.filter { Self.isRemoteImagePage($0) }
        guard !remotePages.isEmpty else { return }

        var indexByKey: [String: Int] = [:]
        indexByKey.reserveCapacity(remotePages.count)
        for (idx, page) in remotePages.enumerated() {
            indexByKey[page.key] = idx
        }

        let limit = max(1, min(count, remotePages.count))
        if var existing = chapters[chapterKey] {
            existing.preloadLimit = max(existing.preloadLimit ?? 0, limit)
            chapters[chapterKey] = existing
        } else {
            chapters[chapterKey] = ChapterQueue(
                chapterKey: chapterKey,
                pages: remotePages,
                pageIndexByKey: indexByKey,
                source: source,
                focusIndex: 0,
                preloadLimit: limit
            )
        }
        nextChapterKey = chapterKey
        pumpQueue()
    }

    func updateFocus(chapterKey: String, pageIndex: Int) {
        guard !isShutDown, var queue = chapters[chapterKey] else { return }
        let clamped = queue.pages.isEmpty ? 0 : min(max(pageIndex, 0), queue.pages.count - 1)
        guard queue.focusIndex != clamped else { return }
        queue.focusIndex = clamped
        chapters[chapterKey] = queue

        if chapterKey == activeChapterKey {
            cancelDistantBackgroundDownloads(for: chapterKey, focusIndex: clamped)
        }
        pumpQueue()
    }

    func setFullChapterPreloadEnabled(_ enabled: Bool) {
        guard !isShutDown else { return }
        if !enabled {
            cancelAllBackgroundOnlyDownloads()
        } else {
            pumpQueue()
        }
    }

    func pauseBackgroundPreload(seconds: TimeInterval = 6) {
        guard !isShutDown else { return }
        backgroundPausedUntil = Date().addingTimeInterval(seconds)
        cache.clearMemoryCache()
        cancelAllBackgroundOnlyDownloads()

        resumePreloadTask?.cancel()
        resumePreloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.pumpQueue()
        }
    }

    // MARK: - On-Demand Page Loading

    func loadPagePayload(
        chapterKey: String,
        page: Page,
        source: AidokuRunner.Source?,
        forceRefresh: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> ReaderCachedPagePayload {
        guard !isShutDown, !isPausedForChapterSwitch else { throw CancellationError() }

        let pageKey = page.key
        if !forceRefresh, let cached = await cache.cachedPayload(chapterKey: chapterKey, pageKey: pageKey) {
            return cached
        }

        let downloadKey = PageDownloadKey(chapterKey: chapterKey, pageKey: pageKey)
        if forceRefresh {
            cache.removePage(chapterKey: chapterKey, pageKey: pageKey)
            chapters[chapterKey]?.failedBackgroundKeys.remove(pageKey)
            if let existing = inFlight[downloadKey], existing.waiterCount == 0 {
                existing.task?.cancel()
                inFlight.removeValue(forKey: downloadKey)
            }
        }

        let token = UUID()
        let entry: InFlightEntry
        if let existing = inFlight[downloadKey], !existing.isFinished {
            existing.isPriority = true
            existing.waiterCount += 1
            if let onProgress {
                existing.progressHandlers[token] = onProgress
            }
            entry = existing
        } else {
            makeRoomForPriorityDownloadIfNeeded()
            let pageIndex = chapters[chapterKey]?.pageIndexByKey[pageKey] ?? max(page.index, 0)
            entry = startDownloadEntry(
                key: downloadKey,
                page: page,
                pageIndex: pageIndex,
                source: source ?? chapters[chapterKey]?.source,
                isPriority: true,
                waiterCount: 1,
                initialProgressToken: token,
                initialProgress: onProgress
            )
        }

        guard let task = entry.task else {
            throw CancellationError()
        }

        defer {
            detachWaiter(key: downloadKey, entry: entry, token: token)
        }
        return try await task.value
    }

    // MARK: - Cleanup

    func cancelAndClearChapter(_ chapterKey: String) {
        chapters.removeValue(forKey: chapterKey)
        if activeChapterKey == chapterKey {
            activeChapterKey = nil
        }
        if nextChapterKey == chapterKey {
            nextChapterKey = nil
        }

        let keysToCancel = inFlight.keys.filter { $0.chapterKey == chapterKey }
        for key in keysToCancel {
            if let entry = inFlight.removeValue(forKey: key) {
                entry.task?.cancel()
            }
        }
        cache.clearChapter(chapterKey)
        pumpQueue()
    }

    func cancelAllAndClear() {
        isShutDown = true
        resumePreloadTask?.cancel()
        resumePreloadTask = nil
        chapters.removeAll()
        activeChapterKey = nil
        nextChapterKey = nil

        for entry in inFlight.values {
            entry.task?.cancel()
        }
        inFlight.removeAll()

        fetcher.invalidate()
        cache.clearAll()
    }
}

// MARK: - Scheduler
extension ReaderChapterLoader {
    private func pumpQueue() {
        guard !isShutDown, !isPausedForChapterSwitch else { return }

        // 1. Priority front window for the active chapter: focus, +1, +2, +3 in strict order.
        if let activeChapterKey, let activeQueue = chapters[activeChapterKey], !activeQueue.pages.isEmpty {
            let start = activeQueue.focusIndex
            let end = min(start + Self.frontWindowCount, activeQueue.pages.count)
            for idx in start..<end {
                guard inFlight.count < Self.maxTotalConcurrent else { break }
                let priorityCount = inFlight.values.filter { $0.isPriority || $0.waiterCount > 0 }.count
                guard priorityCount < Self.maxPriorityConcurrent else { break }

                let page = activeQueue.pages[idx]
                let key = PageDownloadKey(chapterKey: activeChapterKey, pageKey: page.key)
                if cache.hasCachedPayload(chapterKey: activeChapterKey, pageKey: page.key)
                    || inFlight[key] != nil
                    || activeQueue.failedBackgroundKeys.contains(page.key)
                {
                    continue
                }
                _ = startDownloadEntry(
                    key: key,
                    page: page,
                    pageIndex: idx,
                    source: activeQueue.source,
                    isPriority: true,
                    waiterCount: 0,
                    initialProgressToken: nil,
                    initialProgress: nil
                )
            }
        }

        // 2. Sequential background lane for the rest of the chapter (+ optional next chapter preview).
        guard AppSettings.reader.preloadFullChapter.get(), Date() >= backgroundPausedUntil else {
            return
        }

        while inFlight.count < Self.maxTotalConcurrent {
            let bgCount = inFlight.values.filter { !$0.isPriority && $0.waiterCount == 0 }.count
            guard bgCount < Self.maxBackgroundConcurrent else { break }
            guard let candidate = nextSequentialBackgroundCandidate() else { break }

            _ = startDownloadEntry(
                key: candidate.key,
                page: candidate.page,
                pageIndex: candidate.pageIndex,
                source: candidate.source,
                isPriority: false,
                waiterCount: 0,
                initialProgressToken: nil,
                initialProgress: nil
            )
        }
    }

    private func nextSequentialBackgroundCandidate() -> (
        key: PageDownloadKey,
        page: Page,
        pageIndex: Int,
        source: AidokuRunner.Source?
    )? {
        if let activeChapterKey, let activeQueue = chapters[activeChapterKey], !activeQueue.pages.isEmpty {
            let focus = activeQueue.focusIndex
            // Strict ascending order from current focus through end of chapter
            for idx in focus..<activeQueue.pages.count {
                let page = activeQueue.pages[idx]
                let key = PageDownloadKey(chapterKey: activeChapterKey, pageKey: page.key)
                if cache.hasCachedPayload(chapterKey: activeChapterKey, pageKey: page.key)
                    || inFlight[key] != nil
                    || activeQueue.failedBackgroundKeys.contains(page.key)
                {
                    continue
                }
                return (key, page, idx, activeQueue.source)
            }

            // If user opened mid-chapter, also fill pages before focus (closest first)
            if focus > 0 {
                for idx in stride(from: focus - 1, through: 0, by: -1) {
                    let page = activeQueue.pages[idx]
                    let key = PageDownloadKey(chapterKey: activeChapterKey, pageKey: page.key)
                    if cache.hasCachedPayload(chapterKey: activeChapterKey, pageKey: page.key)
                        || inFlight[key] != nil
                        || activeQueue.failedBackgroundKeys.contains(page.key)
                    {
                        continue
                    }
                    return (key, page, idx, activeQueue.source)
                }
            }
        }

        // Current chapter is completely scheduled/cached; preload leading pages of next chapter if registered.
        if let nextChapterKey, let nextQueue = chapters[nextChapterKey], !nextQueue.pages.isEmpty {
            let limit = min(nextQueue.preloadLimit ?? 6, nextQueue.pages.count)
            for idx in 0..<limit {
                let page = nextQueue.pages[idx]
                let key = PageDownloadKey(chapterKey: nextChapterKey, pageKey: page.key)
                if cache.hasCachedPayload(chapterKey: nextChapterKey, pageKey: page.key)
                    || inFlight[key] != nil
                    || nextQueue.failedBackgroundKeys.contains(page.key)
                {
                    continue
                }
                return (key, page, idx, nextQueue.source)
            }
        }

        return nil
    }

    private func cancelDistantBackgroundDownloads(for chapterKey: String, focusIndex: Int) {
        let keepRange = focusIndex..<(focusIndex + Self.frontWindowCount)
        let keysToCancel = inFlight.compactMap { key, entry -> PageDownloadKey? in
            guard entry.waiterCount == 0 else { return nil }
            if key.chapterKey != chapterKey {
                return key
            }
            return keepRange.contains(entry.pageIndex) ? nil : key
        }
        for key in keysToCancel {
            if let entry = inFlight.removeValue(forKey: key) {
                entry.task?.cancel()
            }
        }
    }

    private func cancelAllBackgroundOnlyDownloads() {
        let keysToCancel = inFlight.compactMap { key, entry -> PageDownloadKey? in
            entry.waiterCount == 0 && !entry.isPriority ? key : nil
        }
        for key in keysToCancel {
            if let entry = inFlight.removeValue(forKey: key) {
                entry.task?.cancel()
            }
        }
    }

    private func makeRoomForPriorityDownloadIfNeeded() {
        guard inFlight.count >= Self.maxTotalConcurrent else { return }
        let activeFocus = activeChapterKey.flatMap { chapters[$0]?.focusIndex } ?? 0
        let victim = inFlight.values
            .filter { $0.waiterCount == 0 }
            .max { lhs, rhs in
                let lhsNonActive = lhs.key.chapterKey != activeChapterKey
                let rhsNonActive = rhs.key.chapterKey != activeChapterKey
                if lhsNonActive != rhsNonActive {
                    return !lhsNonActive && rhsNonActive
                }
                return abs(lhs.pageIndex - activeFocus) < abs(rhs.pageIndex - activeFocus)
            }
        if let victim {
            inFlight.removeValue(forKey: victim.key)
            victim.task?.cancel()
        }
    }

    private func startDownloadEntry(
        key: PageDownloadKey,
        page: Page,
        pageIndex: Int,
        source: AidokuRunner.Source?,
        isPriority: Bool,
        waiterCount: Int,
        initialProgressToken: UUID?,
        initialProgress: (@Sendable (Int64, Int64) -> Void)?
    ) -> InFlightEntry {
        let entry = InFlightEntry(
            key: key,
            pageIndex: pageIndex,
            isPriority: isPriority,
            waiterCount: waiterCount
        )
        if let initialProgressToken, let initialProgress {
            entry.progressHandlers[initialProgressToken] = initialProgress
        }

        let maxAttempts = isPriority ? 3 : 2
        let fetcher = self.fetcher
        let cache = self.cache
        let pageImageURL = page.imageURL
        let pageContext = page.context

        entry.task = Task<ReaderCachedPagePayload, Error> { [weak self] in
            do {
                guard let urlString = pageImageURL, let url = URL(string: urlString) else {
                    throw ReaderChapterLoaderError.invalidURL
                }

                let processesPages = source?.features.processesPages == true
                let retryDelaysNs: [UInt64] = [600_000_000, 1_500_000_000]
                var lastError: Error = ReaderChapterLoaderError.emptyData

                for attempt in 0..<maxAttempts {
                    try Task.checkCancellation()

                    if attempt > 0 {
                        let delay = retryDelaysNs[min(attempt - 1, retryDelaysNs.count - 1)]
                        try await Task.sleep(nanoseconds: delay)
                        try Task.checkCancellation()
                    }

                    let urlRequest: URLRequest
                    if let source {
                        urlRequest = await ReaderNetworkRecovery.withTimeout(nanoseconds: 15_000_000_000) {
                            await source.getModifiedImageRequest(url: url, context: pageContext)
                        } ?? URLRequest(url: url)
                    } else {
                        urlRequest = URLRequest(url: url)
                    }

                    do {
                        let payload = try await fetcher.fetch(
                            request: urlRequest,
                            timeoutSeconds: 20
                        ) { [weak self] completed, total in
                            Task { [weak self] in
                                await self?.notifyProgress(key: key, completed: completed, total: total)
                            }
                        }

                        try Task.checkCancellation()

                        if !processesPages {
                            if !(200...299).contains(payload.statusCode) {
                                throw ReaderChapterLoaderError.httpStatus(payload.statusCode)
                            }
                            if payload.data.isEmpty {
                                throw ReaderChapterLoaderError.emptyData
                            }
                        }

                        await cache.storePayload(
                            payload,
                            chapterKey: key.chapterKey,
                            pageKey: key.pageKey,
                            saveMetadata: processesPages
                        )
                        await self?.recordFetchSuccess(host: url.host)
                        await self?.completeEntry(key: key, entry: entry)
                        return payload
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                        let isRecoverable = ReaderNetworkRecovery.isRecoverableNetworkError(error)
                        await self?.recordFetchFailure(
                            host: url.host,
                            source: source,
                            isRecoverable: isRecoverable
                        )
                        if
                            !isRecoverable,
                            case let ReaderChapterLoaderError.httpStatus(code) = error,
                            (400...499).contains(code),
                            code != 408,
                            code != 429
                        {
                            break
                        }
                    }
                }

                await self?.markBackgroundFailureIfNeeded(key: key, entry: entry)
                await self?.completeEntry(key: key, entry: entry)
                throw lastError
            } catch {
                await self?.completeEntry(key: key, entry: entry)
                throw error
            }
        }

        inFlight[key] = entry
        return entry
    }

    private func notifyProgress(key: PageDownloadKey, completed: Int64, total: Int64) {
        guard let entry = inFlight[key], !entry.progressHandlers.isEmpty else { return }
        for handler in entry.progressHandlers.values {
            handler(completed, total)
        }
    }

    private func detachWaiter(key: PageDownloadKey, entry: InFlightEntry, token: UUID) {
        guard inFlight[key] === entry else { return }
        entry.progressHandlers.removeValue(forKey: token)
        entry.waiterCount = max(entry.waiterCount - 1, 0)
        pumpQueue()
    }

    private func completeEntry(key: PageDownloadKey, entry: InFlightEntry) {
        guard !entry.isFinished else { return }
        entry.isFinished = true
        if inFlight[key] === entry {
            inFlight.removeValue(forKey: key)
        }
        pumpQueue()
    }

    private func markBackgroundFailureIfNeeded(key: PageDownloadKey, entry: InFlightEntry) {
        if entry.waiterCount == 0 {
            chapters[key.chapterKey]?.failedBackgroundKeys.insert(key.pageKey)
        }
    }

    private func recordFetchSuccess(host: String?) async {
        consecutiveNetworkFailures = 0
        await ReaderNetworkRecovery.shared.recordImageSuccess(host: host)
    }

    private func recordFetchFailure(
        host: String?,
        source _: AidokuRunner.Source?,
        isRecoverable: Bool
    ) async {
        guard !isPausedForChapterSwitch else { return }
        if isRecoverable {
            consecutiveNetworkFailures += 1
        }
        let now = Date()
        if consecutiveNetworkFailures >= 2, now.timeIntervalSince(lastSessionResetAt) >= Self.sessionResetCooldown {
            lastSessionResetAt = now
            consecutiveNetworkFailures = 0
            LogManager.logger.warn("Resetting dedicated reader URLSession after repeated failures (\(host ?? "*"))")
            await fetcher.resetSession()
        }
    }

    private static func isRemoteImagePage(_ page: Page) -> Bool {
        guard
            page.type == .imagePage,
            page.image == nil,
            page.zipURL == nil,
            page.base64 == nil,
            page.text == nil,
            let urlString = page.imageURL,
            let url = URL(string: urlString),
            !url.isFileURL
        else {
            return false
        }
        return true
    }
}
