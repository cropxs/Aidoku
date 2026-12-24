//
//  MangaManager.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/14/22.
//

import AidokuRunner
import BackgroundTasks
import CoreData
import Nuke
import UIKit

actor MangaManager {
    static let shared = MangaManager()

    private static let taskIdentifier = (Bundle.main.bundleIdentifier ?? "") + ".libraryRefresh"

    private var libraryRefreshTask: Task<(), Never>?
    private var libraryRefreshProgressTask: Task<(), Never>?
    private var onLibraryRefreshProgress: (@MainActor (Progress) -> Void)?

    private var targetCategory: String?
    private var skipReachabilityCheck: Bool = false
    private var currentRefreshIsManual: Bool = false
    private var refreshCompletedCount: Int = 0
    private var refreshTotalCount: Int = 0

    private static let maxConcurrentLibraryUpdateTasks = 4
    private static let libraryUpdatePerMangaTimeoutNs: UInt64 = 20_000_000_000

    private struct LibraryRefreshItem: Sendable {
        let mangaId: MangaIdentifier
        let manga: AidokuRunner.Manga
        let hasExistingCover: Bool
    }

    private struct PersistRefreshOutcome: Sendable {
        let summary: NotificationManager.NewChaptersSummary?
        let didUpdateData: Bool
    }

    nonisolated func getNextChapter(
        manga: AidokuRunner.Manga,
        chapters: [AidokuRunner.Chapter],
        readingHistory: [String: (page: Int, date: Int)],
        sortAscending: Bool
    ) -> AidokuRunner.Chapter? {
        let resumeLastOpened = AppSettings.library.resumeLastOpenedChapter.get()

        // 1. Resume Reading: Find the most recently read chapter that isn't
        // completed, unless the "resume last opened" option is enabled.
        var selectedChapter: AidokuRunner.Chapter?
        var selectedDate: Int = -1

        for chapter in chapters {
            guard
                let history = readingHistory[chapter.id],
                resumeLastOpened || history.page != -1,
                history.date > selectedDate
            else { continue }

            if chapter.locked {
                let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
                let isDownloaded = DownloadManager.shared.getDownloadStatus(for: identifier) == .finished
                guard isDownloaded else { continue }
            }

            selectedDate = history.date
            selectedChapter = chapter
        }

        if let selectedChapter {
            return selectedChapter
        }

        // 2. Fallback: Find first uncompleted chapter in sort order (Start Reading)
        let sorted = sortAscending ? chapters : chapters.reversed()

        return sorted.first(where: { chapter in
            let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
            let isDownloaded = DownloadManager.shared.getDownloadStatus(for: identifier) == .finished
            let isUnlocked = !chapter.locked || isDownloaded
            let history = readingHistory[chapter.id]
            let isCompleted = history?.page ?? 0 == -1

            return isUnlocked && !isCompleted
        })
    }

    /// Fetches the stored chapters for a manga in the user's sort order, along with the next chapter to read.
    nonisolated func getNextChapter(
        mangaId: MangaIdentifier,
        fallbackChapters: [AidokuRunner.Chapter]? = nil,
        fetchIfNeeded: Bool = false
    ) async -> (chapters: [AidokuRunner.Chapter], nextChapter: AidokuRunner.Chapter?) {
        let readingHistory = await CoreDataManager.shared.getReadingHistory(mangaId: mangaId)
        var chapters = await CoreDataManager.shared.getChapters(mangaId: mangaId)
            .map { $0.toNew() }

        // chapters are only stored for manga in the library, so fall back to the ones we have loaded
        if chapters.isEmpty {
            if let fallbackChapters, !fallbackChapters.isEmpty {
                chapters = fallbackChapters
            } else if fetchIfNeeded, let source = await SourceManager.shared.source(for: mangaId.sourceKey) {
                let manga = AidokuRunner.Manga(sourceKey: mangaId.sourceKey, key: mangaId.mangaKey, title: "")
                let updatedManga = try? await source.getMangaUpdate(
                    manga: manga,
                    needsDetails: false,
                    needsChapters: true
                )
                chapters = updatedManga?.chapters ?? []
            }
        }

        let filters = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getMangaChapterFilters(
                mangaId: mangaId,
                context: context
            )
        }
        let sortOption = ChapterSortOption(flags: filters.flags)
        let sortAscending = filters.flags & ChapterFlagMask.sortAscending != 0

        let sortedChapters: [AidokuRunner.Chapter] = switch sortOption {
            case .sourceOrder:
                sortAscending ? chapters.reversed() : chapters
            case .chapter:
                chapters.sorted {
                    let lhs = $0.chapterNumber ?? -1
                    let rhs = $1.chapterNumber ?? -1
                    return sortAscending ? lhs < rhs : lhs > rhs
                }
            case .uploadDate:
                chapters.sorted {
                    let lhs = $0.dateUploaded ?? .distantPast
                    let rhs = $1.dateUploaded ?? .distantPast
                    return sortAscending ? lhs < rhs : lhs > rhs
                }
        }

        let manga = AidokuRunner.Manga(sourceKey: mangaId.sourceKey, key: mangaId.mangaKey, title: "")
        let nextChapter = getNextChapter(
            manga: manga,
            chapters: sortedChapters,
            readingHistory: readingHistory,
            sortAscending: sortAscending
        )

        return (sortedChapters, nextChapter)
    }
}

// MARK: - Library Managing
extension MangaManager {
    func addToLibrary(
        manga: AidokuRunner.Manga,
        chapters: [AidokuRunner.Chapter] = [],
        fetchMangaDetails: Bool = false
    ) async {
        var manga = manga
        var chapters = chapters
        // update manga or chapters
        if fetchMangaDetails || chapters.isEmpty {
            if let source = await SourceManager.shared.source(for: manga.sourceKey) {
                manga = (try? await source.getMangaUpdate(manga: manga, needsDetails: fetchMangaDetails, needsChapters: chapters.isEmpty)) ?? manga
                chapters = manga.chapters ?? chapters
            }
        }
        await CoreDataManager.shared.container.performBackgroundTask { [manga, chapters] context in
            CoreDataManager.shared.addToLibrary(
                manga: manga,
                chapters: chapters,
                context: context
            )
            // add to default category
            let defaultCategory = AppSettings.library.defaultCategory.get()
            if let defaultCategory {
                let hasCategory = CoreDataManager.shared.hasCategory(title: defaultCategory, context: context)
                if hasCategory {
                    CoreDataManager.shared.addCategoriesToManga(
                        mangaId: manga.identifier,
                        categories: [defaultCategory],
                        context: context
                    )
                }
            }
            do {
                try context.save()
            } catch {
                LogManager.logger.error("MangaManager.addToLibrary: \(error.localizedDescription)")
            }
        }
        // add enhanced trackers
        await TrackerManager.shared.bindEnhancedTrackers(manga: manga)

        let mangaId = manga.identifier
        let categories = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getCategories(mangaId: mangaId, context: context).compactMap(\.title)
        }
        await SyncTombstoneStore.shared.clearLibraryRemoved(mangaId)
        await LibraryIndexStore.shared.recordAdded(manga: manga, categories: categories)

        await MainActor.run {
            NotificationCenter.default.post(name: .addToLibrary, object: mangaId)
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            GitHubSyncManager.shared.scheduleSync()
        }
    }

    func removeFromLibrary(mangaId: MangaIdentifier) async {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.removeManga(mangaId: mangaId, context: context)
            CoreDataManager.shared.removeChapters(mangaId: mangaId, context: context)
            CoreDataManager.shared.removeTracks(mangaId: mangaId, context: context)
            do {
                try context.save()
            } catch {
                LogManager.logger.error("Failed to remove manga: \(error)")
            }
        }
        await SyncTombstoneStore.shared.recordLibraryRemoved([mangaId])
        await LibraryIndexStore.shared.recordRemoved(mangaIds: [mangaId])
        await MainActor.run {
            NotificationCenter.default.post(name: .removeFromLibrary, object: mangaId)
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            NotificationCenter.default.post(name: .updateTrackers, object: nil)
            GitHubSyncManager.shared.scheduleSync()
        }
    }

    func removeFromLibrary(mangaIds: [MangaIdentifier]) async {
        if mangaIds.count > 100 {
            await UIApplication.shared.appDelegate?.showLoadingIndicator()
        }
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.removeFromLibrary(ids: mangaIds, context: context)
            do {
                try context.save()
            } catch {
                LogManager.logger.error("Failed to remove multiple manga: \(error)")
            }
        }
        await SyncTombstoneStore.shared.recordLibraryRemoved(mangaIds)
        await LibraryIndexStore.shared.recordRemoved(mangaIds: mangaIds)
        await MainActor.run {
            for id in mangaIds {
                NotificationCenter.default.post(name: .removeFromLibrary, object: id)
            }
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            NotificationCenter.default.post(name: .updateTrackers, object: nil)
            GitHubSyncManager.shared.scheduleSync()
        }
        await UIApplication.shared.appDelegate?.hideLoadingIndicator()
    }

    func restoreToLibrary(
        manga: Manga,
        chapters: [Chapter],
        trackItems: [TrackItem],
        categories: [String]
    ) async {
        let newManga = manga.toNew()
        let newChapters = chapters.map { $0.toNew() }
        let lastOpened = manga.lastOpened
        let lastUpdated = manga.lastUpdated
        let lastUpdatedChapters = manga.lastUpdatedChapters
        let lastChapter = manga.lastChapter
        let lastRead = manga.lastRead
        let dateAdded = manga.dateAdded

        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.addToLibrary(
                manga: newManga,
                chapters: newChapters,
                context: context
            )

            if let libraryObject = CoreDataManager.shared.getLibraryManga(
                mangaId: newManga.identifier,
                context: context
            ) {
                if
                    let lastOpened,
                    let lastUpdated,
                    let lastUpdatedChapters,
                    let dateAdded
                {
                    libraryObject.lastOpened = lastOpened
                    libraryObject.lastUpdated = lastUpdated
                    libraryObject.lastUpdatedChapters = lastUpdatedChapters
                    libraryObject.lastChapter = lastChapter
                    libraryObject.lastRead = lastRead
                    libraryObject.dateAdded = dateAdded
                }
            }

            for item in trackItems {
                CoreDataManager.shared.createTrack(
                    id: item.id,
                    trackerId: item.trackerId,
                    mangaId: item.mangaId,
                    title: item.title,
                    context: context
                )
            }

            for category in categories {
                let hasCategory = CoreDataManager.shared.hasCategory(title: category, context: context)
                if !hasCategory {
                    CoreDataManager.shared.createCategory(title: category, context: context)
                }
            }
            CoreDataManager.shared.addCategoriesToManga(
                mangaId: newManga.identifier,
                categories: categories,
                context: context
            )

            do {
                try context.save()
            } catch {
                LogManager.logger.error(
                    "MangaManager.restoreToLibrary: \(error.localizedDescription)")
            }
        }
    }

    static func shouldAskForCategories() async -> Bool {
        let categories = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getCategoryTitles(sorted: false, context: context)
        }
        guard !categories.isEmpty else { return false }
        if
            let defaultCategory = AppSettings.library.defaultCategory.get(),
            defaultCategory == "none" || categories.contains(defaultCategory)
        {
            return false
        }
        return true
    }

    /// Checks whether a manga with the same normalized title already exists in the library
    /// and asks the user to confirm before adding a duplicate entry, offering quick jump to existing entry.
    @MainActor
    static func confirmAddToLibraryIfNeeded(manga: AidokuRunner.Manga) async -> Bool {
        let duplicates = await LibraryIndexStore.shared.findDuplicates(
            forTitle: manga.title,
            excluding: manga.identifier
        )
        guard !duplicates.isEmpty else { return true }
        guard let delegate = UIApplication.shared.appDelegate, delegate.topViewController != nil else {
            return true
        }

        let entries = await LibraryIndexStore.shared.allEntries()
        let entriesByKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
        let summaryLines = duplicates.prefix(3).map { dup -> String in
            let full = entriesByKey[dup.key] ?? dup
            let sourceName = SourceManager.shared.store.source(for: full.sourceId)?.name ?? full.sourceId
            if let chNum = full.latestChapterNumber {
                let chStr = chNum.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(chNum)) : String(chNum)
                return "• \(sourceName)（已读至第 \(chStr) 话）"
            } else if let chTitle = full.latestChapterTitle, !chTitle.isEmpty {
                return "• \(sourceName)（\(chTitle)）"
            }
            return "• \(sourceName)"
        }
        let message = NSLocalizedString("DUPLICATE_MANGA_ALERT_MESSAGE")
            + "\n\n书架已有记录：\n"
            + summaryLines.joined(separator: "\n")

        let primaryDuplicate = duplicates[0]

        return await withCheckedContinuation { continuation in
            delegate.presentAlert(
                title: NSLocalizedString("DUPLICATE_MANGA_ALERT_TITLE"),
                message: message,
                actions: [
                    UIAlertAction(title: NSLocalizedString("CANCEL"), style: .cancel) { _ in
                        continuation.resume(returning: false)
                    },
                    UIAlertAction(title: "查看书架已有漫画", style: .default) { _ in
                        Task { @MainActor in
                            Self.openExistingLibraryManga(primaryDuplicate)
                        }
                        continuation.resume(returning: false)
                    },
                    UIAlertAction(title: NSLocalizedString("CONTINUE_ADDING"), style: .default) { _ in
                        continuation.resume(returning: true)
                    }
                ]
            )
        }
    }

    @MainActor
    private static func openExistingLibraryManga(_ entry: LibraryMangaIndexEntry) {
        let source = SourceManager.shared.store.source(for: entry.sourceId)
        let stored = CoreDataManager.shared.getManga(mangaId: entry.identifier)?.toNewManga()
        let targetManga = stored ?? AidokuRunner.Manga(
            sourceKey: entry.sourceId,
            key: entry.mangaId,
            title: entry.title,
            cover: entry.cover
        )
        let nav = UIApplication.shared.appDelegate?.navigationController
        let vc = MangaViewController(source: source, manga: targetManga, parent: nav?.topViewController)
        nav?.pushViewController(vc, animated: true)
    }
}

// MARK: - Category Managing
extension MangaManager {
    func setCategories(mangaId: MangaIdentifier, categories: [String]) async {
        await CoreDataManager.shared.setMangaCategories(
            mangaId: mangaId,
            categories: categories
        )
        await LibraryIndexStore.shared.recordCategories(mangaId: mangaId, categories: categories)
        NotificationCenter.default.post(name: .updateMangaCategories, object: MangaInfo(id: mangaId))
        await MainActor.run {
            GitHubSyncManager.shared.scheduleSync()
        }
    }
}

// MARK: - Library Updating
extension MangaManager {
    nonisolated func register() {
#if !targetEnvironment(simulator)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { @Sendable [weak self] task in
            guard let self else { return }

            task.expirationHandler = {
                Task {
                    await self.libraryRefreshTask?.cancel()
                }
                task.setTaskCompleted(success: false)
            }

            Task { @Sendable in
                await self.refreshLibrary(category: self.targetCategory, task: task as? ProgressReporting)

                task.setTaskCompleted(success: true)
            }
        }
#endif
    }

    func scheduleLibraryRefresh() {
        let lastUpdated = AppSettings.library.lastUpdated.get()
        let interval: Double = switch AppSettings.library.updateInterval.get() {
            case "12hours": 43200
            case "daily": 86400
            case "2days": 172800
            case "weekly": 604800
            default: 0
        }
        guard interval > 0 else {
#if !targetEnvironment(simulator)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
#endif
            return
        }
        let nextUpdateTime = lastUpdated + interval

        if nextUpdateTime < Date.now {
            guard !AppSettings.flags.libraryRefreshInProgress.get() else { return }
            // interval time has passed, refresh now
            Task {
                await refreshLibrary()
            }
        } else {
#if !targetEnvironment(simulator)
            // schedule task for the future
            let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
            request.earliestBeginDate = nextUpdateTime
            request.requiresExternalPower = false
            request.requiresNetworkConnectivity = true

            Task {
                do {
                    try await BGTaskScheduler.shared.submit(request: request)
                } catch {
                    LogManager.logger.error("Could not schedule library refresh: \(error)")
                }
            }
#endif
        }
    }

    func backgroundRefreshLibrary(
        category: String? = nil,
        skipReachabilityCheck: Bool = false,
        manualRefresh: Bool = false
    ) async {
        targetCategory = category
        self.skipReachabilityCheck = skipReachabilityCheck

#if !targetEnvironment(simulator)
        // Manual pull-to-refresh and sideloaded builds always run directly in the foreground
        // so BGContinuedProcessingTaskRequest cannot defer or silently drop the refresh.
        if
            !manualRefresh,
            !AppSettings.flags.isSideloaded.get(),
            #available(iOS 26.0, *),
            AppSettings.library.backgroundRefresh.get(),
            !ProcessInfo.processInfo.isMacCatalystApp
        {
            let request = BGContinuedProcessingTaskRequest(
                identifier: Self.taskIdentifier,
                title: NSLocalizedString("REFRESHING_LIBRARY"),
                subtitle: NSLocalizedString("PROCESSING_ENTRIES")
            )
            do {
                try await BGTaskScheduler.shared.submit(request: request)
                return
            } catch {
                LogManager.logger.error("Failed to start background library refresh: \(error)")
            }
        }
#endif

        await refreshLibrary(category: category, manualRefresh: manualRefresh)
    }

    /// Refresh manga objects in library.
    func refreshLibrary(
        category: String? = nil,
        forceAll: Bool = false,
        manualRefresh: Bool = false,
        task: (ProgressReporting & Sendable)? = nil
    ) async {
        let tabController = await UIApplication.shared.firstKeyWindow?.rootViewController as? TabBarController
        let isExplicitFullRefresh = forceAll || manualRefresh

        if let existingTask = libraryRefreshTask {
            if isExplicitFullRefresh && !currentRefreshIsManual {
                existingTask.cancel()
                await existingTask.value
            } else {
                // wait for already running library refresh
                await existingTask.value
                self.targetCategory = nil
                self.skipReachabilityCheck = false
                return
            }
        }

        // spawn new library refresh
        currentRefreshIsManual = isExplicitFullRefresh
        AppSettings.flags.libraryRefreshInProgress.set(true)
        let newTask = Task {
            await doLibraryRefresh(
                category: category,
                skipReachabilityCheck: skipReachabilityCheck,
                forceAll: forceAll,
                manualRefresh: manualRefresh,
                task: task,
                refreshStarted: {
                    await tabController?.showLibraryRefreshView()

                    self.onLibraryRefreshProgress = { progress in
                        tabController?.setLibraryRefreshProgress(Float(progress.fractionCompleted))
                        task?.progress.totalUnitCount = progress.totalUnitCount
                        task?.progress.completedUnitCount = progress.completedUnitCount
                        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
                            task.updateTitle(
                                NSLocalizedString("REFRESHING_LIBRARY"),
                                subtitle: String(format: NSLocalizedString("%i_OF_%i"), progress.completedUnitCount, progress.totalUnitCount)
                            )
                        }
                    }
                }
            )
            libraryRefreshTask = nil
            currentRefreshIsManual = false
            AppSettings.flags.libraryRefreshInProgress.reset()
        }
        libraryRefreshTask = newTask
        await newTask.value

        self.targetCategory = nil
        self.skipReachabilityCheck = false

        // wait 0.5s for final progress animation to complete
        try? await Task.sleep(nanoseconds: 500_000_000)
        await tabController?.hideAccessoryView()

        NotificationCenter.default.post(name: .updateLibrary, object: nil)

        scheduleLibraryRefresh()
    }

    /// Check if a manga should skip updating based on skip options.
    private nonisolated func shouldSkip(
        manga: Manga,
        options: [String],
        excludedCategories: [String] = [],
        loadedSourceKeys: Set<String>,
        ignoreNextUpdateTime: Bool = false,
        context: NSManagedObjectContext
    ) -> Bool {
        // update strategy is never
        if manga.updateStrategy == .never {
            return true
        }
        // next update time hasn't been reached (bypassed on manual pull-to-refresh)
        if !ignoreNextUpdateTime, let nextUpdateTime = manga.nextUpdateTime {
            if nextUpdateTime > Date() {
                return true
            }
        }
        // source is missing
        if !loadedSourceKeys.contains(manga.sourceId) {
            return true
        }
        // completed
        if options.contains("completed") && manga.status == .completed {
            return true
        }
        // has unread chapters
        if options.contains("hasUnread") && CoreDataManager.shared.unreadCount(
            mangaId: manga.identifier,
            lang: manga.langFilter,
            scanlators: manga.scanlatorFilter,
            context: context
        ) > 0 {
            return true
        }
        // has no read chapters
        if options.contains("notStarted") && CoreDataManager.shared.readCount(
            mangaId: manga.identifier,
            lang: manga.langFilter,
            scanlators: manga.scanlatorFilter,
            context: context
        ) == 0 {
            return true
        }

        if !excludedCategories.isEmpty {
            // check if excluded via category
            let categories = CoreDataManager.shared.getCategories(
                mangaId: manga.identifier,
                context: context
            ).compactMap { $0.title }

            if !categories.isEmpty {
                if excludedCategories.contains(where: categories.contains) {
                    return true
                }
            }
        }

        return false
    }

    private func doLibraryRefresh(
        category: String?,
        skipReachabilityCheck: Bool,
        forceAll: Bool,
        manualRefresh: Bool = false,
        task: ProgressReporting? = nil,
        refreshStarted: (() async -> Void)? = nil
    ) async {
        // make sure user agent and sources have loaded before doing library refresh
        _ = await UserAgentProvider.shared.getUserAgent()
        await SourceManager.shared.waitForSourcesLoad()

        // process failed tracker updates first
        await TrackerManager.shared.processPendingUpdates()

        // check if connected to wi-fi
        if
            !skipReachabilityCheck,
            AppSettings.library.updateOnlyOnWifi.get(),
            Reachability.getConnectionType() != .wifi
        {
            return
        }

        // Manual pull-to-refresh checks all titles in the current library/category instead of
        // silently skipping titles that have unread chapters, haven't been started, or have
        // a future nextUpdateTime.
        let ignoreSkipFilters = forceAll || manualRefresh
        let skipOptions = ignoreSkipFilters ? [] : AppSettings.library.skipTitles.get()
        let excludedCategories = forceAll ? [] : AppSettings.library.excludedUpdateCategories.get().filter { $0 != category }
        let updateMetadata = forceAll || AppSettings.library.refreshMetadata.get()

        let allLoadedSourceKeys = await Set(SourceManager.shared.getLoadedSources().map { $0.key })

        // fetch and filter library items from db
        let (hasAnyLibraryManga, filteredItems, coverOnlyManga): (Bool, [LibraryRefreshItem], [AidokuRunner.Manga]) =
            await CoreDataManager.shared.container.performBackgroundTask { context in
                let allManga = CoreDataManager.shared.getLibraryManga(category: category, context: context)
                    .compactMap { $0.manga?.toManga() }
                guard !allManga.isEmpty else {
                    return (false, [], [])
                }

                var regular: [LibraryRefreshItem] = []
                var missingCoverOnly: [AidokuRunner.Manga] = []
                for manga in allManga {
                    let hasExistingCover = !(manga.coverUrl?.absoluteString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty ?? true)
                    let skipped = self.shouldSkip(
                        manga: manga,
                        options: skipOptions,
                        excludedCategories: excludedCategories,
                        loadedSourceKeys: allLoadedSourceKeys,
                        ignoreNextUpdateTime: ignoreSkipFilters,
                        context: context
                    )
                    if !skipped {
                        regular.append(LibraryRefreshItem(
                            mangaId: manga.identifier,
                            manga: manga.toNew(),
                            hasExistingCover: hasExistingCover
                        ))
                    } else if
                        manga.updateStrategy != .never,
                        allLoadedSourceKeys.contains(manga.sourceId),
                        !hasExistingCover,
                        !CoreDataManager.shared.hasEditedKey(mangaId: manga.identifier, key: .cover, context: context)
                    {
                        missingCoverOnly.append(manga.toNew())
                    }
                }
                return (true, regular, missingCoverOnly)
            }

        guard hasAnyLibraryManga else {
            return
        }

        await refreshStarted?()

        refreshTotalCount = filteredItems.count
        refreshCompletedCount = 0
        if filteredItems.isEmpty {
            updateLibraryRefreshProgress(completed: 1, total: 1)
        } else {
            updateLibraryRefreshProgress(completed: 0, total: filteredItems.count)
        }

        let isBackground = await UIApplication.shared.applicationState != .active
        let notificationsEnabled = isBackground && NotificationManager.shared.isEnabled()

        // Group items by source so different sources refresh concurrently without
        // hammering any single WASM source simultaneously.
        var orderedSourceKeys: [String] = []
        var itemsBySource: [String: [LibraryRefreshItem]] = [:]
        for item in filteredItems {
            let sourceKey = item.mangaId.sourceKey
            if itemsBySource[sourceKey] == nil {
                orderedSourceKeys.append(sourceKey)
            }
            itemsBySource[sourceKey, default: []].append(item)
        }
        let sourceBuckets = orderedSourceKeys.compactMap { itemsBySource[$0] }

        var pendingNotifications: [NotificationManager.NewChaptersSummary] = []
        var anyDataUpdated = false

        let maxConcurrent = min(Self.maxConcurrentLibraryUpdateTasks, max(sourceBuckets.count, 1))
        await withTaskGroup(of: ([NotificationManager.NewChaptersSummary], Bool).self) { group in
            var nextBucketIndex = 0
            for _ in 0..<maxConcurrent {
                guard nextBucketIndex < sourceBuckets.count, !Task.isCancelled else { break }
                let bucket = sourceBuckets[nextBucketIndex]
                nextBucketIndex += 1
                group.addTask {
                    await self.refreshSourceBucket(
                        bucket,
                        updateMetadata: updateMetadata,
                        notificationsEnabled: notificationsEnabled
                    )
                }
            }

            while let (bucketSummaries, bucketUpdated) = await group.next() {
                if !bucketSummaries.isEmpty {
                    pendingNotifications.append(contentsOf: bucketSummaries)
                }
                if bucketUpdated {
                    anyDataUpdated = true
                }
                if nextBucketIndex < sourceBuckets.count, !Task.isCancelled {
                    let bucket = sourceBuckets[nextBucketIndex]
                    nextBucketIndex += 1
                    group.addTask {
                        await self.refreshSourceBucket(
                            bucket,
                            updateMetadata: updateMetadata,
                            notificationsEnabled: notificationsEnabled
                        )
                    }
                }
            }
        }

        if notificationsEnabled, !pendingNotifications.isEmpty {
            await NotificationManager.shared.notifyNewChapters(pendingNotifications)
        }

        var filledAnyCover = false
        if !coverOnlyManga.isEmpty {
            for manga in coverOnlyManga {
                guard !Task.isCancelled else { break }
                if let fetchedCover = await Self.fetchMissingCoverWithFallback(manga: manga) {
                    if await CoreDataManager.shared.updateMissingCover(
                        mangaId: manga.identifier,
                        coverUrl: fetchedCover
                    ) {
                        filledAnyCover = true
                    }
                }
            }
        }

        if anyDataUpdated || filledAnyCover {
            _ = await LibraryIndexStore.shared.rebuildFromCoreData()
        }

        AppSettings.library.lastUpdated.set(Date.now)
    }

    private nonisolated func refreshSourceBucket(
        _ bucket: [LibraryRefreshItem],
        updateMetadata: Bool,
        notificationsEnabled: Bool
    ) async -> ([NotificationManager.NewChaptersSummary], Bool) {
        var bucketSummaries: [NotificationManager.NewChaptersSummary] = []
        var bucketUpdated = false
        for item in bucket {
            guard !Task.isCancelled else { break }
            let needsCoverDetails = updateMetadata || !item.hasExistingCover
            if let newManga = await Self.fetchMangaUpdateForLibraryRefresh(
                manga: item.manga,
                needsDetails: needsCoverDetails,
                retryMissingCover: !item.hasExistingCover
            ) {
                let outcome = await Self.persistRefreshedLibraryManga(
                    mangaId: item.mangaId,
                    mangaTitle: item.manga.title,
                    newManga: newManga,
                    updateMetadata: updateMetadata
                )
                if outcome.didUpdateData {
                    bucketUpdated = true
                }
                if notificationsEnabled, let summary = outcome.summary {
                    bucketSummaries.append(summary)
                }
            }
            await markRefreshItemCompleted()
        }
        return (bucketSummaries, bucketUpdated)
    }

    private func markRefreshItemCompleted() {
        refreshCompletedCount += 1
        updateLibraryRefreshProgress(completed: refreshCompletedCount, total: refreshTotalCount)
    }

    struct MissingCoverFillResult: Sendable {
        let checkedCount: Int
        let updatedCount: Int
    }

    /// Scans all library manga missing a cover (ignoring skip filters and respecting locked covers) and tries to backfill them.
    func fillMissingLibraryCovers() async -> MissingCoverFillResult {
        _ = await UserAgentProvider.shared.getUserAgent()
        await SourceManager.shared.waitForSourcesLoad()
        let loadedSourceKeys = await Set(SourceManager.shared.getLoadedSources().map(\.key))

        let candidates: [AidokuRunner.Manga] = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getLibraryManga(context: context).compactMap { lib in
                guard let mangaObj = lib.manga else { return nil }
                let existingCover = mangaObj.cover?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard existingCover.isEmpty else { return nil }
                let editedKeys = EditedKeys(rawValue: mangaObj.editedKeys)
                guard !editedKeys.contains(.cover) else { return nil }
                guard loadedSourceKeys.contains(mangaObj.sourceId) else { return nil }
                return mangaObj.toNewManga()
            }
        }

        guard !candidates.isEmpty else {
            return .init(checkedCount: 0, updatedCount: 0)
        }

        var updatedCount = 0
        let maxConcurrent = 4
        await withTaskGroup(of: Bool.self) { group in
            var nextIndex = 0
            for _ in 0..<min(candidates.count, maxConcurrent) {
                let item = candidates[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard let cover = await Self.fetchMissingCoverWithFallback(manga: item) else {
                        return false
                    }
                    return await CoreDataManager.shared.updateMissingCover(
                        mangaId: item.identifier,
                        coverUrl: cover
                    )
                }
            }

            while let updated = await group.next() {
                if updated {
                    updatedCount += 1
                }
                if nextIndex < candidates.count, !Task.isCancelled {
                    let item = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard let cover = await Self.fetchMissingCoverWithFallback(manga: item) else {
                            return false
                        }
                        return await CoreDataManager.shared.updateMissingCover(
                            mangaId: item.identifier,
                            coverUrl: cover
                        )
                    }
                }
            }
        }

        if updatedCount > 0 {
            _ = await LibraryIndexStore.shared.rebuildFromCoreData()
            await MainActor.run {
                NotificationCenter.default.post(name: .updateLibrary, object: nil)
                GitHubSyncManager.shared.scheduleSync()
            }
        }

        return .init(checkedCount: candidates.count, updatedCount: updatedCount)
    }

    private nonisolated static func fetchUpdateWithTimeout(
        source: AidokuRunner.Source,
        manga: AidokuRunner.Manga,
        needsDetails: Bool,
        needsChapters: Bool,
        timeoutNs: UInt64 = libraryUpdatePerMangaTimeoutNs
    ) async -> AidokuRunner.Manga? {
        await withTaskGroup(of: AidokuRunner.Manga?.self) { group in
            group.addTask {
                try? await source.getMangaUpdate(
                    manga: manga,
                    needsDetails: needsDetails,
                    needsChapters: needsChapters
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNs)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private nonisolated static func fetchMissingCoverWithFallback(manga: AidokuRunner.Manga) async -> String? {
        guard let source = await SourceManager.shared.source(for: manga.sourceKey) else {
            return nil
        }

        if let updated = await fetchUpdateWithTimeout(
            source: source,
            manga: manga,
            needsDetails: true,
            needsChapters: false
        ), let cover = Self.nonEmptyCover(updated.cover) {
            return cover
        }

        for _ in 0..<3 {
            guard !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { break }
            if let retry = await fetchUpdateWithTimeout(
                source: source,
                manga: manga,
                needsDetails: true,
                needsChapters: false
            ), let cover = Self.nonEmptyCover(retry.cover) {
                return cover
            }
        }

        return await fetchCoverFromSearch(manga: manga, source: source)
    }

    private nonisolated static func fetchCoverFromSearch(
        manga: AidokuRunner.Manga,
        source: AidokuRunner.Source
    ) async -> String? {
        let query = manga.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !query.isEmpty,
            let page = try? await source.getSearchMangaList(query: query, page: 1, filters: [])
        else {
            return nil
        }
        if let exactKeyMatch = page.entries.first(where: {
            $0.key == manga.key && Self.nonEmptyCover($0.cover) != nil
        }) {
            return Self.nonEmptyCover(exactKeyMatch.cover)
        }
        let targetTitle = LibraryIndexStore.normalizeTitle(manga.title)
        if let titleMatch = page.entries.first(where: {
            LibraryIndexStore.normalizeTitle($0.title) == targetTitle && Self.nonEmptyCover($0.cover) != nil
        }) {
            return Self.nonEmptyCover(titleMatch.cover)
        }
        return nil
    }

    private nonisolated static func nonEmptyCover(_ cover: String?) -> String? {
        guard let trimmed = cover?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func fetchMangaUpdateForLibraryRefresh(
        manga: AidokuRunner.Manga,
        needsDetails: Bool,
        retryMissingCover: Bool
    ) async -> AidokuRunner.Manga? {
        guard let source = await SourceManager.shared.source(for: manga.sourceKey) else {
            return nil
        }

        var bestResult = await fetchUpdateWithTimeout(
            source: source,
            manga: manga,
            needsDetails: needsDetails,
            needsChapters: true
        )

        // Some sources only return chapters reliably when details are also requested
        // (matching MangaView's refresh call). Automatically retry with needsDetails: true.
        if !needsDetails, bestResult?.chapters?.isEmpty ?? true, !Task.isCancelled {
            if let fallbackResult = await fetchUpdateWithTimeout(
                source: source,
                manga: manga,
                needsDetails: true,
                needsChapters: true
            ) {
                if bestResult == nil || !(fallbackResult.chapters?.isEmpty ?? true) {
                    bestResult = fallbackResult
                }
            }
        }

        guard retryMissingCover else {
            return bestResult
        }

        func hasCover(_ value: AidokuRunner.Manga?) -> Bool {
            Self.nonEmptyCover(value?.cover) != nil
        }

        if hasCover(bestResult) {
            return bestResult
        }

        // Automatically retry 3 times for manga missing a cover when cover fetch fails or returns empty
        for _ in 0..<3 {
            guard !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { break }

            guard let retryResult = await fetchUpdateWithTimeout(
                source: source,
                manga: manga,
                needsDetails: true,
                needsChapters: true
            ) else {
                continue
            }

            if bestResult == nil {
                bestResult = retryResult
            } else if hasCover(retryResult) {
                var merged = retryResult
                if merged.chapters?.isEmpty ?? true, let existingChapters = bestResult?.chapters, !existingChapters.isEmpty {
                    merged.chapters = existingChapters
                }
                bestResult = merged
            } else if (bestResult?.chapters?.isEmpty ?? true), let retryChapters = retryResult.chapters, !retryChapters.isEmpty {
                bestResult?.chapters = retryChapters
            }

            if hasCover(bestResult) {
                break
            }
        }

        if !hasCover(bestResult), let fallbackCover = await fetchCoverFromSearch(manga: manga, source: source) {
            if bestResult == nil {
                var skeleton = manga
                skeleton.cover = fallbackCover
                bestResult = skeleton
            } else {
                bestResult?.cover = fallbackCover
            }
        }

        return bestResult
    }

    private nonisolated static func persistRefreshedLibraryManga(
        mangaId: MangaIdentifier,
        mangaTitle: String?,
        newManga: AidokuRunner.Manga,
        updateMetadata: Bool
    ) async -> PersistRefreshOutcome {
        await CoreDataManager.shared.container.performBackgroundTask { context -> PersistRefreshOutcome in
            guard
                let libraryObject = CoreDataManager.shared.getLibraryManga(
                    mangaId: mangaId,
                    context: context
                ),
                let mangaObject = libraryObject.manga
            else {
                return PersistRefreshOutcome(summary: nil, didUpdateData: false)
            }

            let existingCover = mangaObject.cover
            let hasExistingCover = !(existingCover?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let editedKeys = EditedKeys(rawValue: mangaObject.editedKeys)
            let shouldFillMissingCover = !hasExistingCover
                && !editedKeys.contains(.cover)
                && !(newManga.cover?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

            if updateMetadata {
                Self.loadSafelyUpdatingMetadata(mangaObject: mangaObject, from: newManga)
            } else if shouldFillMissingCover {
                mangaObject.cover = newManga.cover
            }

            var notifiableCount = 0
            var chaptersUpdated = false
            var hasNewChapters = false
            if let chapters = newManga.chapters, !chapters.isEmpty {
                let newChapters = CoreDataManager.shared.setChapters(
                    chapters,
                    mangaId: mangaId,
                    context: context
                )
                chaptersUpdated = true
                if !newChapters.isEmpty {
                    hasNewChapters = true
                    let scanlatorFilter = mangaObject.scanlatorFilter ?? []
                    for chapter in newChapters
                    where
                        (mangaObject.langFilter != nil ? chapter.lang == mangaObject.langFilter : true)
                        && (!scanlatorFilter.isEmpty ? scanlatorFilter.contains(chapter.scanlator ?? "") : true)
                    {
                        CoreDataManager.shared.createMangaUpdate(
                            mangaId: mangaId,
                            chapterObject: chapter,
                            context: context
                        )
                        notifiableCount += 1
                    }
                    libraryObject.lastChapter = chapters.compactMap { $0.dateUploaded }.max()
                    libraryObject.lastUpdatedChapters = Date.now
                }
            }

            if updateMetadata || shouldFillMissingCover || chaptersUpdated {
                libraryObject.lastUpdated = Date.now
            }

            if context.hasChanges {
                try? context.save()
            }

            let summary: NotificationManager.NewChaptersSummary? = if notifiableCount > 0 {
                NotificationManager.NewChaptersSummary(
                    mangaIdentifier: mangaId,
                    mangaTitle: mangaObject.title.isEmpty ? (mangaTitle ?? "") : mangaObject.title,
                    chapterCount: notifiableCount
                )
            } else {
                nil
            }
            return PersistRefreshOutcome(
                summary: summary,
                didUpdateData: hasNewChapters || shouldFillMissingCover
            )
        }
    }

    nonisolated static func loadSafelyUpdatingMetadata(
        mangaObject: MangaObject,
        from newManga: AidokuRunner.Manga
    ) {
        let existingTitle = mangaObject.title
        let existingAuthor = mangaObject.author
        let existingArtist = mangaObject.artist
        let existingDesc = mangaObject.desc
        let existingTags = mangaObject.tags
        let existingCover = mangaObject.cover
        let existingUrl = mangaObject.url
        let isCoverLocked = EditedKeys(rawValue: mangaObject.editedKeys).contains(.cover)

        mangaObject.load(from: newManga)

        // Never replace a locked or existing non-empty cover during background refresh
        if isCoverLocked || !(existingCover?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            mangaObject.cover = existingCover
        }
        if mangaObject.title.isEmpty, !existingTitle.isEmpty {
            mangaObject.title = existingTitle
        }
        if mangaObject.author?.isEmpty ?? true, let existingAuthor, !existingAuthor.isEmpty {
            mangaObject.author = existingAuthor
        }
        if mangaObject.artist?.isEmpty ?? true, let existingArtist, !existingArtist.isEmpty {
            mangaObject.artist = existingArtist
        }
        if mangaObject.desc?.isEmpty ?? true, let existingDesc, !existingDesc.isEmpty {
            mangaObject.desc = existingDesc
        }
        if mangaObject.tags?.isEmpty ?? true, let existingTags, !existingTags.isEmpty {
            mangaObject.tags = existingTags
        }
        if mangaObject.url?.isEmpty ?? true, let existingUrl, !existingUrl.isEmpty {
            mangaObject.url = existingUrl
        }
    }

    private func updateLibraryRefreshProgress(completed: Int, total: Int) {
        libraryRefreshProgressTask?.cancel()
        libraryRefreshProgressTask = Task {
            // buffer progress updates by 100ms
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            let progress = Progress(totalUnitCount: Int64(max(total, 1)))
            progress.completedUnitCount = Int64(min(completed, max(total, 1)))
            await onLibraryRefreshProgress?(progress)
        }
    }
}

// MARK: - Detail Editing
extension MangaManager {
    // sets uploaded cover image and returns the new cover url
    func setCover(manga: AidokuRunner.Manga, cover: PlatformImage) async -> String? {
        if manga.isLocal() {
            return await LocalFileManager.shared.setCover(for: manga.key, image: cover)
        }

        // upload cover image to Documents/Covers/id.png
        let documentsDirectory = FileManager.default.documentDirectory
        let targetDirectory = documentsDirectory.appendingPathComponent("Covers")
        let ext = if #available(iOS 17.0, *) {
            "heic"
        } else {
            "png"
        }
        var targetUrl = targetDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        while targetUrl.exists {
            targetUrl = targetDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        }
        targetDirectory.createDirectory()
        do {
            let data = if #available(iOS 17.0, *) {
                cover.heicData()
            } else {
                cover.pngData()
            }
            try data?.write(to: targetUrl)
        } catch {
            LogManager.logger.error("MangaManager.setMangaCover: \(error.localizedDescription)")
            return nil
        }

        // set cover in coredata
        let coverUrl = "aidoku-image:///Covers/\(targetUrl.lastPathComponent)"
        await CoreDataManager.shared.setCover(
            mangaId: manga.identifier,
            coverUrl: coverUrl
        )

        return coverUrl
    }

    func resetCover(manga: AidokuRunner.Manga) async -> String? {
        guard let source = await SourceManager.shared.source(for: manga.sourceKey) else { return nil }

        // fetch new manga details (for cover)
        let newManga = try? await source.getMangaUpdate(
            manga: manga,
            needsDetails: true,
            needsChapters: false
        )

        guard let cover = newManga?.cover else { return nil }

        // set new cover and get old cover url
        let originalCover = await CoreDataManager.shared.setCover(
            mangaId: manga.identifier,
            coverUrl: cover,
            original: true
        )

        // if the original cover is an aidoku image, remove it
        if originalCover != cover, let originalCover, let url = URL(string: originalCover)?.toAidokuFileUrl() {
            url.removeItem()
        }

        return cover
    }
}

// MARK: Migration
extension MangaManager {
    func migrate(
        copy: Bool,
        forceRemoveFromLibrary: Bool = false,
        fromSeries: [AidokuRunner.Manga],
        toSeries: [MangaIdentifier: AidokuRunner.Manga?],
        withChapters: [MangaIdentifier: [AidokuRunner.Chapter]] = [:],
        progressReport: (@Sendable (Float) -> Void)? = nil
    ) async {
        let newDetails = await fetchNewDetails(
            fromSeries: fromSeries,
            toSeries: toSeries,
            withChapters: withChapters,
            progressReport: { counter in
                if let progressReport {
                    progressReport(Float(counter) / Float(max(fromSeries.count * 2, 1)))
                }
            }
        )

        let removesOldFromLibrary = !copy || forceRemoveFromLibrary
        var migratedResults: [(from: AidokuRunner.Manga, to: AidokuRunner.Manga)] = []

        await withTaskGroup(of: (from: AidokuRunner.Manga, to: AidokuRunner.Manga)?.self) { group in
            let batchSize = 10
            var counter = fromSeries.count

            for i in stride(from: 0, to: fromSeries.count, by: batchSize) {
                let batch = Array(fromSeries[i..<min(i + batchSize, fromSeries.count)])

                for oldManga in batch {
                    group.addTask {
                        guard
                            let details = newDetails[oldManga.identifier]
                        else { return nil }

                        let newManga = details.0
                        let newChapters = details.1

                        return await Self.migrate(
                            copy: copy,
                            forceRemoveFromLibrary: forceRemoveFromLibrary,
                            from: oldManga,
                            to: newManga,
                            withChapters: newChapters
                        )
                    }
                }

                for await result in group {
                    counter += 1
                    if let progressReport {
                        progressReport(Float(counter) / Float(max(fromSeries.count * 2, 1)))
                    }
                    if let result {
                        migratedResults.append(result)
                        if removesOldFromLibrary {
                            await TrackerManager.shared.bindEnhancedTrackers(manga: result.to)
                            await MainActor.run {
                                NotificationCenter.default.post(name: .migratedManga, object: result)
                            }
                        }
                    }
                }
            }
        }

        guard !migratedResults.isEmpty else { return }

        var removedOldIds: [MangaIdentifier] = []
        for result in migratedResults {
            await SyncTombstoneStore.shared.clearLibraryRemoved(result.to.identifier)
            if removesOldFromLibrary, result.from.identifier != result.to.identifier {
                removedOldIds.append(result.from.identifier)
            }
        }

        if removesOldFromLibrary {
            if !removedOldIds.isEmpty {
                await SyncTombstoneStore.shared.recordLibraryRemoved(removedOldIds)
            }
            Self.migrateManualPins(for: migratedResults)
        }

        _ = await LibraryIndexStore.shared.rebuildFromCoreData()

        await MainActor.run {
            for oldId in removedOldIds {
                NotificationCenter.default.post(name: .removeFromLibrary, object: oldId)
            }
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            NotificationCenter.default.post(name: .updateTrackers, object: nil)
            NotificationCenter.default.post(name: .updateHistory, object: nil)
            GitHubSyncManager.shared.scheduleSync()
        }
    }

    private nonisolated static func migrateManualPins(
        for results: [(from: AidokuRunner.Manga, to: AidokuRunner.Manga)]
    ) {
        var pinned = UserDefaults.standard.stringArray(forKey: LibraryViewModel.manualPinnedKeysDefaultsKey) ?? []
        guard !pinned.isEmpty else { return }

        var changed = false
        for result in results where result.from.identifier != result.to.identifier {
            let oldKey = LibraryViewModel.manualPinKey(for: result.from.identifier)
            let newKey = LibraryViewModel.manualPinKey(for: result.to.identifier)
            if let index = pinned.firstIndex(of: oldKey) {
                pinned.remove(at: index)
                if !pinned.contains(newKey) {
                    pinned.insert(newKey, at: index)
                }
                changed = true
            }
        }
        if changed {
            UserDefaults.standard.set(pinned, forKey: LibraryViewModel.manualPinnedKeysDefaultsKey)
        }
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private static func migrate(
        copy: Bool,
        forceRemoveFromLibrary: Bool,
        from oldManga: AidokuRunner.Manga,
        to newManga: AidokuRunner.Manga,
        withChapters newChapters: [AidokuRunner.Chapter]
    ) async -> (AidokuRunner.Manga, AidokuRunner.Manga)? {
        let removesOldFromLibrary = !copy || forceRemoveFromLibrary

        // migrate settings
        if let readingMode = UserDefaults.standard.string(forKey: "Reader.readingMode.\(oldManga.identifier)") {
            UserDefaults.standard.set(readingMode, forKey: "Reader.readingMode.\(newManga.identifier)")
            if removesOldFromLibrary && oldManga.identifier != newManga.identifier {
                UserDefaults.standard.removeObject(forKey: "Reader.readingMode.\(oldManga.identifier)")
            }
        }

        // add new item to library if copying
        if copy {
            let inLibrary = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
                let storedNewManga = CoreDataManager.shared.getManga(
                    mangaId: newManga.identifier,
                    context: context
                )
                guard let storedNewManga else {
                    return false // add to library
                }
                // update details
                storedNewManga.load(from: newManga)
                // ensure the existing manga object actually has a LibraryMangaObject
                if storedNewManga.libraryObject == nil {
                    let libraryObject = LibraryMangaObject(context: context)
                    libraryObject.manga = storedNewManga
                    libraryObject.lastChapter = newChapters.compactMap { $0.dateUploaded }.max()
                }
                // update chapters
                CoreDataManager.shared.setChapters(
                    newChapters,
                    mangaId: newManga.identifier,
                    context: context
                )
                try? context.save()
                return true
            }
            if !inLibrary {
                await MangaManager.shared.addToLibrary(
                    manga: newManga,
                    chapters: newChapters
                )
            }
        }

        // migrate/copy data
        let result: (AidokuRunner.Manga, AidokuRunner.Manga)? = await CoreDataManager.shared.container.performBackgroundTask { context in
            do {
                // Read old history, categories, and timestamps BEFORE deleting/mutating oldManga
                let oldLibraryObject = CoreDataManager.shared.getLibraryManga(
                    mangaId: oldManga.identifier,
                    context: context
                )
                let oldCategories = CoreDataManager.shared.getCategories(
                    mangaId: oldManga.identifier,
                    context: context
                )
                let oldDateAdded = oldLibraryObject?.dateAdded
                let oldLastOpened = oldLibraryObject?.lastOpened
                let oldLastRead = oldLibraryObject?.lastRead

                let storedOldHistory = CoreDataManager.shared.getHistoryForManga(
                    mangaId: oldManga.identifier,
                    context: context
                )

                var maxChapterRead = storedOldHistory
                    .compactMap { $0.chapter?.chapter != nil ? $0.chapter : nil }
                    .max { $0.chapter!.decimalValue < $1.chapter!.decimalValue }?
                    .chapter?.floatValue

                if maxChapterRead == nil || maxChapterRead == -1 {
                    // try finding max volume read instead, in case of no chapters
                    maxChapterRead = storedOldHistory
                        .compactMap { $0.chapter?.volume != nil ? $0.chapter : nil }
                        .max { $0.volume!.decimalValue < $1.volume!.decimalValue }?
                        .volume?.floatValue
                }

                // update manga object in library with new data
                // remove old entry if the new one already exists in library
                if !copy {
                    var mangaObjectToUpdate: MangaObject?

                    // new is already stored in CoreData (different sourceKey or mangaKey)
                    if newManga.identifier != oldManga.identifier, let storedNewManga = CoreDataManager.shared.getManga(
                        mangaId: newManga.identifier,
                        context: context
                    ) {
                        mangaObjectToUpdate = storedNewManga
                        let targetLibraryObject: LibraryMangaObject
                        if let existingLib = storedNewManga.libraryObject {
                            targetLibraryObject = existingLib
                        } else {
                            let newLib = LibraryMangaObject(context: context)
                            newLib.manga = storedNewManga
                            targetLibraryObject = newLib
                        }
                        if let oldDateAdded { targetLibraryObject.dateAdded = oldDateAdded }
                        if let oldLastOpened { targetLibraryObject.lastOpened = oldLastOpened }
                        if let oldLastRead { targetLibraryObject.lastRead = oldLastRead }
                        if !oldCategories.isEmpty {
                            CoreDataManager.shared.addCategoriesToManga(
                                mangaId: newManga.identifier,
                                categories: oldCategories,
                                context: context
                            )
                        }
                        // remove all old entries
                        CoreDataManager.shared.removeManga(
                            mangaId: oldManga.identifier,
                            context: context
                        )
                    } else if
                        let existingOldManga = CoreDataManager.shared.getManga(
                            mangaId: oldManga.identifier,
                            context: context
                        ),
                        existingOldManga.fileInfo == nil
                    {
                        // get existing old object to replace data with new details
                        mangaObjectToUpdate = existingOldManga
                        if existingOldManga.libraryObject == nil {
                            let newLib = LibraryMangaObject(context: context)
                            newLib.manga = existingOldManga
                        }
                    } else {
                        // Local-file manga or missing old object: create a clean new MangaObject + LibraryMangaObject
                        let created = CoreDataManager.shared.createManga(newManga, context: context)
                        let newLib = LibraryMangaObject(context: context)
                        newLib.manga = created
                        if let oldDateAdded { newLib.dateAdded = oldDateAdded }
                        if let oldLastOpened { newLib.lastOpened = oldLastOpened }
                        if let oldLastRead { newLib.lastRead = oldLastRead }
                        if !oldCategories.isEmpty {
                            CoreDataManager.shared.addCategoriesToManga(
                                mangaId: newManga.identifier,
                                categories: oldCategories,
                                context: context
                            )
                        }
                        if newManga.identifier != oldManga.identifier {
                            CoreDataManager.shared.removeManga(
                                mangaId: oldManga.identifier,
                                context: context
                            )
                        }
                        mangaObjectToUpdate = created
                    }

                    mangaObjectToUpdate?.editedKeys = 0
                    mangaObjectToUpdate?.load(from: newManga, override: true)
                    if let targetLib = mangaObjectToUpdate?.libraryObject {
                        if let latestChapterDate = newChapters.compactMap({ $0.dateUploaded }).max() {
                            targetLib.lastChapter = latestChapterDate
                        }
                        targetLib.lastUpdated = Date.now
                    }

                    // Ensure no duplicate old manga/library entries remain for oldManga.identifier
                    if newManga.identifier != oldManga.identifier {
                        let dupRequest = MangaObject.fetchRequest()
                        dupRequest.predicate = NSPredicate(
                            format: "sourceId == %@ AND id == %@",
                            oldManga.sourceKey,
                            oldManga.key
                        )
                        for dup in (try? context.fetch(dupRequest)) ?? [] where dup !== mangaObjectToUpdate {
                            if dup.fileInfo != nil {
                                if let lib = dup.libraryObject {
                                    context.delete(lib)
                                }
                            } else {
                                context.delete(dup)
                            }
                        }
                        let dupLibRequest = LibraryMangaObject.fetchRequest()
                        dupLibRequest.predicate = NSPredicate(
                            format: "manga.sourceId == %@ AND manga.id == %@",
                            oldManga.sourceKey,
                            oldManga.key
                        )
                        for dupLib in (try? context.fetch(dupLibRequest)) ?? [] where dupLib !== mangaObjectToUpdate?.libraryObject {
                            context.delete(dupLib)
                        }
                    }
                }

                // copy categories & timestamps when copying
                if copy {
                    if !oldCategories.isEmpty {
                        CoreDataManager.shared.addCategoriesToManga(
                            mangaId: newManga.identifier,
                            categories: oldCategories,
                            context: context
                        )
                    }
                    if let newLib = CoreDataManager.shared.getLibraryManga(
                        mangaId: newManga.identifier,
                        context: context
                    ) {
                        if let oldDateAdded { newLib.dateAdded = oldDateAdded }
                        if let oldLastOpened { newLib.lastOpened = oldLastOpened }
                        if let oldLastRead { newLib.lastRead = oldLastRead }
                    }
                }

                // remove old chapters and history
                if !copy {
                    CoreDataManager.shared.removeChapters(
                        mangaId: oldManga.identifier,
                        context: context
                    )

                    CoreDataManager.shared.removeHistory(
                        mangaId: oldManga.identifier,
                        context: context
                    )

                    // store new chapters
                    CoreDataManager.shared.setChapters(
                        newChapters,
                        mangaId: newManga.identifier,
                        context: context
                    )
                }

                // mark new chapters as read
                if let maxChapterRead {
                    var chaptersToMark = newChapters.filter({ $0.chapterNumber ?? Float.greatestFiniteMagnitude <= maxChapterRead })
                    if chaptersToMark.isEmpty {
                        // fall back to using volume numbers instead, in case the source we're migrating to uses volumes
                        chaptersToMark = newChapters.filter({ $0.volumeNumber ?? Float.greatestFiniteMagnitude <= maxChapterRead })
                    }
                    if !chaptersToMark.isEmpty {
                        CoreDataManager.shared.setCompleted(
                            chapterIds: chaptersToMark.map {
                                .init(sourceKey: newManga.sourceKey, mangaKey: newManga.key, chapterKey: $0.key)
                            },
                            context: context
                        )
                    }
                }

                // migrate trackers
                let trackItems = CoreDataManager.shared.getTracks(
                    mangaId: oldManga.identifier,
                    context: context
                )

                for item in trackItems {
                    guard
                        let trackId = item.id,
                        let trackerId = item.trackerId,
                        !CoreDataManager.shared.hasTrack(
                            trackerId: trackerId,
                            mangaId: newManga.identifier,
                            context: context
                        ),
                        let tracker = TrackerManager.getTracker(id: trackerId),
                        tracker.canRegister(mangaId: newManga.identifier)
                    else {
                        if removesOldFromLibrary && newManga.identifier != oldManga.identifier {
                            context.delete(item)
                        }
                        continue
                    }

                    if copy && !forceRemoveFromLibrary {
                        CoreDataManager.shared.createTrack(
                            id: trackId,
                            trackerId: trackerId,
                            mangaId: newManga.identifier,
                            title: item.title,
                            context: context
                        )
                    } else {
                        item.sourceId = newManga.sourceKey
                        item.mangaId = newManga.key
                    }
                }

                // When migrating with history (copy == true, forceRemoveFromLibrary == true),
                // remove all old library/manga/chapter/track entries atomically here while preserving HistoryObjects.
                if copy && forceRemoveFromLibrary && newManga.identifier != oldManga.identifier {
                    CoreDataManager.shared.removeManga(
                        mangaId: oldManga.identifier,
                        context: context
                    )
                    CoreDataManager.shared.removeChapters(
                        mangaId: oldManga.identifier,
                        context: context
                    )
                    CoreDataManager.shared.removeTracks(
                        mangaId: oldManga.identifier,
                        context: context
                    )
                }

                try context.save()

                return (from: oldManga, to: newManga)
            } catch {
                LogManager.logger.error("Error migrating manga \(oldManga.key): \(error)")
                return nil
            }
        }

        return result
    }

    private func fetchNewDetails(
        fromSeries: [AidokuRunner.Manga],
        toSeries: [MangaIdentifier: AidokuRunner.Manga?],
        withChapters: [MangaIdentifier: [AidokuRunner.Chapter]],
        progressReport: (Int) -> Void
    ) async -> [MangaIdentifier: (AidokuRunner.Manga, [AidokuRunner.Chapter])] {
        await withTaskGroup(
            of: (MangaIdentifier, AidokuRunner.Manga, [AidokuRunner.Chapter])?.self,
            returning: [MangaIdentifier: (AidokuRunner.Manga, [AidokuRunner.Chapter])].self
        ) { group in
            let batchSize = 5
            var ret: [MangaIdentifier: (AidokuRunner.Manga, [AidokuRunner.Chapter])] = [:]
            var counter = 0

            for i in stride(from: 0, to: fromSeries.count, by: batchSize) {
                let batch = Array(fromSeries[i..<min(i + batchSize, fromSeries.count)])

                for oldManga in batch {
                    group.addTask {
                        guard
                            let newManga = toSeries[oldManga.identifier],
                            let newManga,
                            let source = await SourceManager.shared.source(for: newManga.sourceKey)
                        else { return nil }

                        let newChapters = withChapters[oldManga.identifier]

                        let updatedManga = try? await source.getMangaUpdate(
                            manga: newManga,
                            needsDetails: true,
                            needsChapters: newChapters == nil
                        )

                        let mangaDetails = updatedManga ?? newManga
                        let chapters = newChapters ?? updatedManga?.chapters ?? []

                        return (oldManga.identifier, mangaDetails, chapters)
                    }
                }

                // wait for all results in batch to finish before continuing
                for await result in group {
                    counter += 1
                    progressReport(counter)
                    if let result {
                        ret[result.0] = (result.1, result.2)
                    }
                }
            }

            return ret
        }
    }
}
