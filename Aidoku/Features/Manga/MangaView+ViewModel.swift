//
//  MangaView+ViewModel.swift
//  Aidoku
//
//  Created by Skitty on 4/29/25.
//

import AidokuRunner
import Combine
import SwiftUI

extension MangaView {
    @MainActor
    class ViewModel: ObservableObject {
        @Published var source: AidokuRunner.Source?

        @Published var manga: AidokuRunner.Manga
        @Published var chapters: [AidokuRunner.Chapter] = []
        @Published var otherDownloadedChapters: [AidokuRunner.Chapter] = []

        @Published var readingHistory: [String: (page: Int, date: Int)] = [:]
        @Published var downloadProgress: [String: Float] = [:] // chapterId: progress
        @Published var downloadStatus: [String: DownloadStatus] = [:] // chapterId: status

        @Published var bookmarked = false
        @Published var isCoverLocked = false
        @Published var isRefreshing = false
        @Published var hasCategories = false

        @Published var nextChapter: AidokuRunner.Chapter?
        @Published var readingInProgress = false
        @Published var allChaptersLocked = false
        @Published var allChaptersRead = false
        @Published var initialDataLoaded = false

        @Published var chapterSortOption: ChapterSortOption = .sourceOrder {
            didSet { refilterChapters() }
        }
        @Published var chapterSortAscending = false {
            didSet { refilterChapters() }
        }

        @Published var chapterFilters: [ChapterFilterOption] = [] {
            didSet { refilterChapters() }
        }
        @Published var chapterLangFilter: String? {
            didSet { refilterChapters() }
        }
        @Published var chapterScanlatorFilter: [String] = [] {
            didSet { refilterChapters() }
        }

        @Published var chapterTitleDisplayMode: ChapterTitleDisplayMode

        @Published var crossSourceProgressSuggestion: CrossSourceProgressSuggestion?
        @Published var dismissedCrossSourceSuggestion = false

        @Published var error: Error?

        struct CrossSourceProgressSuggestion: Equatable {
            let entry: LibraryMangaIndexEntry
            let sourceName: String
            let targetChapter: AidokuRunner.Chapter
            let chapterNumberText: String
        }

        private var fetchedDetails = false
        private var markedOpened = false
        private var cancellables = Set<AnyCancellable>()

        init(source: AidokuRunner.Source?, manga: AidokuRunner.Manga) {
            self.source = source
            self.manga = manga

            let key = "Manga.chapterDisplayMode.\(manga.identifier)"
            self.chapterTitleDisplayMode = .init(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .default

            registerNotifications()
        }
    }
}

// MARK: Notifications
extension MangaView.ViewModel {
    private func registerNotifications() {
        registerLibraryNotifications()
        registerSourceNotifications()
        registerHistoryNotifications()
        registerTrackingNotifications()
        registerDownloadsNotifications()
        registerSettingsNotifications()
    }

    private func registerLibraryNotifications() {
        NotificationCenter.default.publisher(for: .updateLibrary)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    await self.loadBookmarked()
                    await self.checkForCategories()
                    if self.bookmarked, !self.isRefreshing {
                        await self.reloadChaptersFromDatabase()
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .updateManga)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let id = output.object as? MangaIdentifier,
                        id == self.manga.identifier
                    else {
                        return
                    }
                    await self.loadBookmarked()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .updateMangaDetails)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let manga = output.object as? AidokuRunner.Manga,
                        manga.identifier == self.manga.identifier
                            else {
                        return
                    }
                    self.manga = manga
                }
            }
            .store(in: &cancellables)

        for name in [
            Notification.Name.addToLibrary,
            Notification.Name.removeFromLibrary
        ] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] output in
                    Task { @MainActor in
                        guard
                            let self,
                            let id = output.object as? MangaIdentifier,
                            id == self.manga.identifier
                        else {
                            return
                        }
                        await self.loadBookmarked()
                    }
                }
                .store(in: &cancellables)
        }

        NotificationCenter.default.publisher(for: .migratedManga)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let migration = output.object as? (from: AidokuRunner.Manga, to: AidokuRunner.Manga),
                        migration.from.identifier == self.manga.identifier,
                        let newSource = SourceManager.shared.store.source(for: migration.to.sourceKey)
                    else {
                        return
                    }
                    self.source = newSource
                    self.manga = migration.to
                    await self.fetchData()
                }
            }
            .store(in: &cancellables)

            NotificationCenter.default.publisher(for: .updateCategories)
                .sink { [weak self] _ in
                    Task {
                        await self?.checkForCategories()
                    }
                }
                .store(in: &cancellables)
    }

    private func registerSourceNotifications() {
        for notification in [Notification.Name.sourceLoaded, Notification.Name.sourceUnloaded] {
            NotificationCenter.default.publisher(for: notification)
                .sink { [weak self] output in
                    Task { @MainActor in
                        guard
                            let self,
                            let sourceKey = output.object as? String,
                            self.manga.sourceKey == sourceKey
                        else {
                            return
                        }
                        self.source = SourceManager.shared.store.source(for: sourceKey)
                    }
                }
                .store(in: &cancellables)
        }
    }

    private func registerHistoryNotifications() {
        NotificationCenter.default.publisher(for: .updateHistory)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    await self.loadHistory()
                    self.chapters = self.filteredChapters()
                    self.updateReadButton()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .historyAdded)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let chapters = output.object as? [ChapterIdentifier]
                            else {
                        return
                    }
                    let date = Int(Date().timeIntervalSince1970)
                    for chapterId in chapters where chapterId.mangaIdentifier == self.manga.identifier {
                        self.readingHistory[chapterId.chapterKey] = (page: -1, date: date)
                    }
                    self.updateReadButton()
                    self.checkForAllReadMarkOpened()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .historyRemoved)
            .sink { [weak self] output in
                guard let self else { return }
                Task { @MainActor in
                    if let chapters = output.object as? [ChapterIdentifier] {
                        for chapterId in chapters where chapterId.mangaIdentifier == self.manga.identifier {
                            self.readingHistory.removeValue(forKey: chapterId.chapterKey)
                        }
                    } else if
                        let mangaId = output.object as? MangaIdentifier,
                        mangaId == self.manga.identifier
                            {
                        self.readingHistory = [:]
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .historySet)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let item = output.object as? (chapterId: ChapterIdentifier, page: Int),
                        item.chapterId.mangaIdentifier == self.manga.identifier,
                        self.readingHistory[item.chapterId.chapterKey]?.page != -1
                            else {
                        return
                    }
                    self.readingHistory[item.chapterId.chapterKey] = (
                        page: item.page,
                        date: Int(Date().timeIntervalSince1970)
                    )
                    self.updateReadButton()
                    self.checkForAllReadMarkOpened()
                }
            }
            .store(in: &cancellables)
    }

    private func registerTrackingNotifications() {
        NotificationCenter.default.publisher(for: .syncTrackItem)
            .sink { [weak self] output in
                guard let self, let item = output.object as? TrackItem else { return }
                Task { @MainActor in
                    await self.checkTrackerSync(item: item)
                }
            }
            .store(in: &cancellables)
    }

    private func registerDownloadsNotifications() {
        NotificationCenter.default.publisher(for: .downloadsQueued)
            .sink { [weak self] output in
                guard let self, let downloads = output.object as? [Download] else { return }
                Task { @MainActor in
                    let chapters = downloads.compactMap {
                        if $0.mangaIdentifier == self.manga.identifier {
                            $0.chapter
                        } else {
                            nil
                        }
                    }
                    for chapter in chapters {
                        self.downloadStatus[chapter.key] = .queued
                        self.downloadProgress[chapter.key] = 0
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .downloadProgressed)
            .sink { [weak self] output in
                Task { @MainActor in
                    guard
                        let self,
                        let download = output.object as? Download,
                        download.mangaIdentifier == self.manga.identifier
                    else {
                        return
                    }
                    self.downloadStatus[download.chapterIdentifier.chapterKey] = .downloading
                    self.downloadProgress[download.chapterIdentifier.chapterKey] = Float(download.progress) / Float(download.total)
                }
            }
            .store(in: &cancellables)

        for name in [
            Notification.Name.downloadFinished,
            Notification.Name.downloadFailed,
            Notification.Name.downloadRemoved,
            Notification.Name.downloadCancelled
        ] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] output in
                    Task { @MainActor in
                        self?.removeDownload(output)
                    }
                }
                .store(in: &cancellables)
        }

        for name in [
            Notification.Name.downloadsRemoved,
            Notification.Name.downloadsCancelled
        ] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] output in
                    Task { @MainActor in
                        self?.removeDownloads(output)
                    }
                }
                .store(in: &cancellables)
        }
    }

    private func registerSettingsNotifications() {
        NotificationCenter.default.publisher(for: .init(AppSettings.library.resumeLastOpenedChapter.key))
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.updateReadButton()
                }
            }
            .store(in: &cancellables)
    }
}

extension MangaView.ViewModel {
    func checkForCategories() async {
        let hasCategories = await CoreDataManager.shared.container.performBackgroundTask { context in
            !CoreDataManager.shared.getCategoryTitles(sorted: false, context: context).isEmpty
        }
        if self.hasCategories != hasCategories {
            self.hasCategories = hasCategories
        }
    }

    func refreshReadButtonState() {
        updateReadButton()
    }

    func reloadChaptersFromDatabase() async {
        let mangaId = manga.identifier
        let dbChapters = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
            CoreDataManager.shared.getChapters(
                mangaId: mangaId,
                context: context
            ).map {
                $0.toNewChapter()
            }
        }
        guard !dbChapters.isEmpty || !(manga.chapters?.isEmpty ?? true) else { return }
        guard dbChapters != manga.chapters else { return }
        var updatedManga = manga
        updatedManga.chapters = dbChapters
        manga = updatedManga
        chapters = filteredChapters()
        await fetchDownloadedChapters()
        await loadDownloadStatus()
        updateReadButton()
    }

    func markUpdatesViewed() async {
        if !AppSettings.general.incognitoMode.get() {
            await MangaUpdateManager.shared.viewAllUpdates(of: manga)
        }
    }

    private func checkForAllReadMarkOpened() {
        guard !markedOpened else { return }
        if getNextChapter() == .allRead {
            markedOpened = true
            Task {
                await CoreDataManager.shared.setOpened(mangaId: manga.identifier)
                NotificationCenter.default.post(name: .openedManga, object: manga.identifier)
            }
        }
    }

    // fetch complete info for manga, called when view appears
    func fetchDetails() async {
        guard !fetchedDetails else { return }
        fetchedDetails = true

        let context = CoreDataManager.shared.context

        if let cachedManga = CoreDataManager.shared.getManga(mangaId: self.manga.identifier, context: context) {
            self.manga = self.manga.copy(from: cachedManga.toNewManga())
        }

        let filters = CoreDataManager.shared.getMangaChapterFilters(mangaId: manga.identifier, context: context)
        chapterSortOption = .init(flags: filters.flags)
        chapterSortAscending = filters.flags & ChapterFlagMask.sortAscending != 0
        chapterFilters = ChapterFilterOption.parseOptions(flags: filters.flags)
        chapterLangFilter = filters.language
        chapterScanlatorFilter = filters.scanlators ?? []

        await loadBookmarked()
        await loadHistory()
        await fetchData()
    }

    // fetches manga data, from coredata if in library or from source if not
    func fetchData() async {
        let mangaId = manga.identifier
        let inLibrary = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
            CoreDataManager.shared.hasLibraryManga(mangaId: mangaId, context: context)
        }
        if inLibrary {
            // load data from db
            let chapters = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
                CoreDataManager.shared.getChapters(
                    mangaId: mangaId,
                    context: context
                ).map {
                    $0.toNewChapter()
                }
            }

            var newManga = self.manga
            newManga.chapters = chapters
            withAnimation {
                self.manga = newManga
                self.chapters = filteredChapters()
            }
        } else if let source {
            // load new data from source
            await source.partialMangaPublisher?.sink { @Sendable newManga in
                Task { @MainActor in
                    withAnimation {
                        self.manga = self.manga.copy(from: newManga)
                        self.chapters = self.filteredChapters()
                    }
                }
            }
            do {
                let newManga = try await source.getMangaUpdate(
                    manga: manga,
                    needsDetails: true,
                    needsChapters: true
                )
                withAnimation {
                    manga = newManga
                    chapters = filteredChapters()
                }
            } catch {
                withAnimation {
                    self.manga.chapters = []
                    self.chapters = []
                    self.error = error
                }
            }
            await source.partialMangaPublisher?.removeSink()
        }
        await fetchDownloadedChapters()
        await loadDownloadStatus()
        updateReadButton()
        initialDataLoaded = true
        await checkCrossSourceProgressSuggestion()
    }

    func checkCrossSourceProgressSuggestion() async {
        guard
            readingHistory.isEmpty,
            !dismissedCrossSourceSuggestion,
            !chapters.isEmpty,
            let match = await LibraryIndexStore.shared.findBestProgressMatch(
                forTitle: manga.title,
                excluding: manga.identifier
            ),
            let targetChNum = match.latestChapterNumber
        else {
            crossSourceProgressSuggestion = nil
            return
        }

        let targetChapter = chapters.first(where: { $0.chapterNumber == targetChNum })
            ?? chapters.filter({ ($0.chapterNumber ?? -1) <= targetChNum && ($0.chapterNumber ?? -1) >= 0 })
                .max(by: { ($0.chapterNumber ?? -1) < ($1.chapterNumber ?? -1) })
        guard let targetChapter else { return }

        let chDisplay = targetChNum.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(targetChNum)) : String(targetChNum)
        let sourceName = SourceManager.shared.store.source(for: match.sourceId)?.name ?? match.sourceId
        crossSourceProgressSuggestion = CrossSourceProgressSuggestion(
            entry: match,
            sourceName: sourceName,
            targetChapter: targetChapter,
            chapterNumberText: chDisplay
        )
    }

    func applyCrossSourceProgress() async {
        guard let suggestion = crossSourceProgressSuggestion else { return }
        let targetNum = suggestion.targetChapter.chapterNumber ?? -1
        var chaptersToComplete = chapters.filter {
            guard let num = $0.chapterNumber else { return false }
            return num < targetNum
        }
        if suggestion.entry.latestReadCompleted == true {
            chaptersToComplete.append(suggestion.targetChapter)
        }
        if !chaptersToComplete.isEmpty {
            await markRead(chapters: chaptersToComplete)
        }
        if suggestion.entry.latestReadCompleted != true,
           let page = suggestion.entry.latestReadPage,
           page > 1 {
            let cid = ChapterIdentifier(
                sourceKey: manga.sourceKey,
                mangaKey: manga.key,
                chapterKey: suggestion.targetChapter.key
            )
            await HistoryManager.shared.setProgress(
                chapterId: cid,
                chapter: suggestion.targetChapter,
                progress: page,
                totalPages: suggestion.entry.latestReadTotal,
                completed: false
            )
        }
        await loadHistory()
        updateReadButton()
        dismissedCrossSourceSuggestion = true
        crossSourceProgressSuggestion = nil
    }

    func dismissCrossSourceSuggestion() {
        dismissedCrossSourceSuggestion = true
        crossSourceProgressSuggestion = nil
    }

    func fetchDownloadedChapters() async {
        let downloadedChapters = await DownloadManager.shared.getDownloadedChapters(for: manga.identifier)
            .filter { chapter in
                !(manga.chapters ?? chapters).contains(where: { $0.key.directoryName == chapter.chapterId.directoryName })
            }
            .map { $0.toChapter() }
            .sorted { (lhs: AidokuRunner.Chapter, rhs: AidokuRunner.Chapter) in
                // Primary sort: by chapter number if both have it
                if let lhsChapter = lhs.chapterNumber, let rhsChapter = rhs.chapterNumber {
                    if lhsChapter != rhsChapter {
                        return lhsChapter > rhsChapter
                    }
                    // If chapter numbers are equal, sort by volume number
                    if let lhsVolume = lhs.volumeNumber, let rhsVolume = rhs.volumeNumber {
                        return lhsVolume > rhsVolume
                    }
                }

                // Secondary sort: by volume number if only one has chapter number
                if let lhsVolume = lhs.volumeNumber, let rhsVolume = rhs.volumeNumber {
                    return lhsVolume > rhsVolume
                }

                // Final fallback: alphabetical comparison of display titles
                let lhsTitle = lhs.title?.lowercased() ?? ""
                let rhsTitle = rhs.title?.lowercased() ?? ""
                return lhsTitle.localizedStandardCompare(rhsTitle) == .orderedDescending
            }
        withAnimation {
            otherDownloadedChapters = downloadedChapters
        }
    }

    func syncTrackerProgress() async {
        // sync progress from page trackers
        await TrackerManager.shared.syncPageTrackerHistory(
            manga: manga,
            chapters: chapters
        )

        // sync progress from regular trackers if auto sync enabled
        if AppSettings.tracking.autoSyncFromTracker.get() {
            let trackItems: [TrackItem] = await CoreDataManager.shared.container.performBackgroundTask { @Sendable [manga] context in
                CoreDataManager.shared.getTracks(
                    mangaId: manga.identifier,
                    context: context
                ).map { $0.toItem() }
            }
            for trackItem in trackItems {
                guard let tracker = TrackerManager.getTracker(id: trackItem.trackerId) else { continue }
                await TrackerManager.shared.syncProgressFromTracker(
                    tracker: tracker,
                    trackItem: trackItem,
                    manga: manga,
                    chapters: chapters
                )
            }
        }
    }

    // refresh manga and chapter data from source, updating db
    func refresh() async {
        guard !isRefreshing, Reachability.getConnectionType() != .none, let source else {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        let mangaId = manga.identifier

        let (inLibrary, coverLocked) = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
            (
                CoreDataManager.shared.hasLibraryManga(mangaId: mangaId, context: context),
                CoreDataManager.shared.hasEditedKey(mangaId: mangaId, key: .cover, context: context)
            )
        }
        isCoverLocked = coverLocked

        do {
            let oldManga = self.manga
            var newManga = try await source.getMangaUpdate(
                manga: oldManga,
                needsDetails: true,
                needsChapters: true
            )

            // When cover is unlocked and response omitted cover, retry and fall back to title search
            if !coverLocked, Self.trimmedNonEmpty(newManga.cover) == nil {
                for _ in 0..<3 {
                    guard !Task.isCancelled else { break }
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { break }
                    if let retryManga = try? await source.getMangaUpdate(
                        manga: oldManga,
                        needsDetails: true,
                        needsChapters: true
                    ) {
                        if Self.trimmedNonEmpty(retryManga.cover) != nil {
                            let existingChapters = newManga.chapters
                            newManga = retryManga
                            if newManga.chapters?.isEmpty ?? true, let existingChapters, !existingChapters.isEmpty {
                                newManga.chapters = existingChapters
                            }
                            break
                        } else if newManga.chapters?.isEmpty ?? true, let retryChapters = retryManga.chapters, !retryChapters.isEmpty {
                            newManga.chapters = retryChapters
                        }
                    }
                }

                if Self.trimmedNonEmpty(newManga.cover) == nil {
                    let query = oldManga.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !query.isEmpty,
                       let searchPage = try? await source.getSearchMangaList(query: query, page: 1, filters: []) {
                        let targetNorm = LibraryIndexStore.normalizeTitle(oldManga.title)
                        if let matched = searchPage.entries.first(where: {
                            ($0.key == oldManga.key || LibraryIndexStore.normalizeTitle($0.title) == targetNorm)
                                && Self.trimmedNonEmpty($0.cover) != nil
                        }) {
                            newManga.cover = Self.trimmedNonEmpty(matched.cover)
                        }
                    }
                }
            }

            if coverLocked || Self.trimmedNonEmpty(newManga.cover) == nil {
                newManga.cover = oldManga.cover
            }

            // Preserve existing metadata if the source temporarily omits it
            if newManga.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !oldManga.title.isEmpty {
                newManga.title = oldManga.title
            }
            if newManga.authors?.isEmpty ?? true, let authors = oldManga.authors, !authors.isEmpty {
                newManga.authors = authors
            }
            if newManga.artists?.isEmpty ?? true, let artists = oldManga.artists, !artists.isEmpty {
                newManga.artists = artists
            }
            if newManga.description?.isEmpty ?? true, let desc = oldManga.description, !desc.isEmpty {
                newManga.description = desc
            }
            if newManga.tags?.isEmpty ?? true, let tags = oldManga.tags, !tags.isEmpty {
                newManga.tags = tags
            }
            if newManga.url == nil, let oldUrl = oldManga.url {
                newManga.url = oldUrl
            }

            var coverChanged = false
            let refreshedCover = Self.trimmedNonEmpty(newManga.cover)

            // update manga in db
            if inLibrary {
                let (resultManga, didChangeCover): (AidokuRunner.Manga?, Bool) =
                    await CoreDataManager.shared.container.performBackgroundTask { [
                        newManga,
                        refreshedCover,
                        chapterLangFilter,
                        chapterScanlatorFilter
                    ] context in
                        guard
                            let libraryObject = CoreDataManager.shared.getLibraryManga(
                                mangaId: mangaId,
                                context: context
                            ),
                            let mangaObject = libraryObject.manga
                        else {
                            return (nil, false)
                        }

                        let previousCover = mangaObject.cover

                        // Safely update details while preserving non-empty fields and locked covers
                        MangaManager.loadSafelyUpdatingMetadata(mangaObject: mangaObject, from: newManga)

                        let editedKeys = EditedKeys(rawValue: mangaObject.editedKeys)
                        if !editedKeys.contains(.cover), let refreshedCover {
                            mangaObject.cover = refreshedCover
                        }
                        let coverDidChange = mangaObject.cover != previousCover

                        if let chapters = newManga.chapters, !chapters.isEmpty {
                            let newChapters = CoreDataManager.shared.setChapters(
                                chapters,
                                mangaId: mangaId,
                                context: context
                            )
                            if !newChapters.isEmpty {
                                // add manga updates
                                for chapter in newChapters
                                where
                                    chapterLangFilter != nil ? chapter.lang == chapterLangFilter : true
                                    && !chapterScanlatorFilter.isEmpty ? chapterScanlatorFilter.contains(chapter.scanlator ?? "") : true
                                {
                                    CoreDataManager.shared.createMangaUpdate(
                                        mangaId: mangaId,
                                        chapterObject: chapter,
                                        context: context
                                    )
                                }
                                libraryObject.lastChapter = chapters.compactMap { $0.dateUploaded }.max()
                                libraryObject.lastUpdatedChapters = Date.now
                            }
                        }

                        let now = Date.now
                        libraryObject.lastUpdated = now

                        if !AppSettings.general.incognitoMode.get() {
                            libraryObject.lastOpened = now.addingTimeInterval(1) // ensure item isn't re-pinned, since it's already open
                        }

                        try? context.save()

                        var result = mangaObject.toNewManga()
                        if newManga.chapters?.isEmpty ?? true {
                            result.chapters = CoreDataManager.shared.getChapters(
                                mangaId: mangaId,
                                context: context
                            ).map { $0.toNewChapter() }
                        } else {
                            result.chapters = newManga.chapters
                        }
                        return (result, coverDidChange)
                    }

                coverChanged = didChangeCover

                if let fetchedChapters = newManga.chapters, !fetchedChapters.isEmpty {
                    await markUpdatesViewed()
                }

                if let resultManga {
                    newManga = resultManga
                }

                if coverChanged {
                    _ = await LibraryIndexStore.shared.rebuildFromCoreData()
                    NotificationCenter.default.post(name: .updateLibrary, object: nil)
                }
                NotificationCenter.default.post(name: .updateManga, object: newManga.identifier)
            } else if newManga.chapters?.isEmpty ?? true, let oldChapters = oldManga.chapters, !oldChapters.isEmpty {
                newManga.chapters = oldChapters
            }

            await loadHistory()

            withAnimation {
                manga = newManga
                chapters = filteredChapters()
            }

            // ensure downloaded chapters are in the correct section if they were added/removed from the main list
            await fetchDownloadedChapters()

            // sync history with tracker
            await syncTrackerProgress()
        } catch {
            if inLibrary {
                let savedChapters = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
                    CoreDataManager.shared.getChapters(
                        mangaId: mangaId,
                        context: context
                    ).map { $0.toNewChapter() }
                }
                withAnimation {
                    if !savedChapters.isEmpty {
                        var updated = self.manga
                        updated.chapters = savedChapters
                        self.manga = updated
                        self.chapters = filteredChapters()
                    }
                    self.error = error
                }
            } else {
                withAnimation {
                    if self.chapters.isEmpty {
                        self.manga.chapters = []
                        self.chapters = []
                    }
                    self.error = error
                }
            }
        }

        updateReadButton()
    }

    private func loadDownloadStatus() async {
        for chapter in (manga.chapters ?? chapters) + otherDownloadedChapters {
            downloadStatus[chapter.key] = DownloadManager.shared.getDownloadStatus(
                for: .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
            )
        }
    }

    private func loadBookmarked() async {
        let mangaId = manga.identifier
        let (inLibrary, coverLocked) = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
            (
                CoreDataManager.shared.hasLibraryManga(
                    mangaId: mangaId,
                    context: context
                ),
                CoreDataManager.shared.hasEditedKey(
                    mangaId: mangaId,
                    key: .cover,
                    context: context
                )
            )
        }
        if bookmarked != inLibrary {
            bookmarked = inLibrary
        }
        if isCoverLocked != coverLocked {
            isCoverLocked = coverLocked
        }
    }

    func toggleCoverLock() async {
        let nextLocked = !isCoverLocked
        await CoreDataManager.shared.setCoverLocked(nextLocked, mangaIds: [manga.identifier])
        isCoverLocked = nextLocked
        NotificationCenter.default.post(name: .updateManga, object: manga.identifier)
        GitHubSyncManager.shared.scheduleSync()
    }

    private nonisolated static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func loadHistory() async {
        readingHistory = await CoreDataManager.shared.getReadingHistory(mangaId: manga.identifier)
    }

    private func checkTrackerSync(item: TrackItem) async {
        guard let tracker = TrackerManager.getTracker(id: item.trackerId) else { return }

        if tracker is PageTracker {
            await TrackerManager.shared.syncPageTrackerHistory(
                tracker: tracker,
                manga: self.manga,
                chapters: self.chapters
            )
            return
        }

        let chaptersToMark = await TrackerManager.shared.getChaptersToSyncProgressFromTracker(
            tracker: tracker,
            trackItem: item,
            manga: self.manga,
            chapters: self.chapters
        ).filter {
            readingHistory[$0.key]?.page != -1 // filter out chapters already marked read
        }

        if !chaptersToMark.isEmpty {
            let alert = UIAlertController(
                title: NSLocalizedString("SYNC_WITH_TRACKER"),
                message: chaptersToMark.count == 1
                    ? NSLocalizedString("SYNC_WITH_TRACKER_INFO_1")
                    : String(format: NSLocalizedString("SYNC_WITH_TRACKER_INFO_%i"), chaptersToMark.count),
                preferredStyle: .alert
            )

            alert.addAction(UIAlertAction(title: NSLocalizedString("CANCEL"), style: .cancel) { _ in })

            alert.addAction(UIAlertAction(title: NSLocalizedString("OK"), style: .default) { [weak self] _ in
                guard let self else { return }
                Task {
                    await HistoryManager.shared.addHistory(
                        mangaId: self.manga.identifier,
                        chapters: chaptersToMark,
                        skipTracker: tracker
                    )
                }
            })

            UIApplication.shared.appDelegate?.visibleViewController?.present(alert, animated: true)
        }
    }
}

extension MangaView.ViewModel {
    // every chapter row shown in the list, across both sections
    var listedChapters: [AidokuRunner.Chapter] {
        chapters + otherDownloadedChapters
    }

    // resolve selected chapter keys, which can come from either the chapter list
    // or the separate downloaded chapters section
    func chapters(forKeys keys: Set<String>) -> [AidokuRunner.Chapter] {
        listedChapters.filter { keys.contains($0.key) }
    }

    // mark given chapters as read in coredata
    func markRead(chapters: [AidokuRunner.Chapter]) async {
        // only mark chapters that are readable as read
        let chapters = chapters.filter { !$0.locked || downloadStatus[$0.key] == .finished }

        await HistoryManager.shared.addHistory(
            mangaId: manga.identifier,
            chapters: chapters
        )
        let date = Int(Date().timeIntervalSince1970)
        for chapter in chapters {
            readingHistory[chapter.key] = (page: -1, date: date)
        }
        updateReadButton()
    }

    // remove coredata history for given chapters
    func markUnread(chapters: [AidokuRunner.Chapter]) async {
        await HistoryManager.shared.removeHistory(
            chapterIds: chapters.map {
                .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key)
            }
        )
        for chapter in chapters {
            readingHistory[chapter.key] = nil
        }
        updateReadButton()
    }

    private func refilterChapters() {
        withAnimation {
            chapters = filteredChapters()
        }
        updateReadButton()
        if bookmarked {
            Task {
                await saveFilters()
            }
        }
    }

    private func removeDownload(_ notification: Notification) {
        var chapter: ChapterIdentifier?
        if let identifier = notification.object as? ChapterIdentifier {
            chapter = identifier
        } else if let download = notification.object as? Download {
            chapter = download.chapterIdentifier
        }
        if let chapter {
            downloadProgress.removeValue(forKey: chapter.chapterKey)
            downloadStatus[chapter.chapterKey] = DownloadManager.shared.getDownloadStatus(for: chapter)
            if let chapterIndex = otherDownloadedChapters.firstIndex(where: { $0.key == chapter.chapterKey }) {
                withAnimation {
                    _ = otherDownloadedChapters.remove(at: chapterIndex)
                }
            }
        }
    }

    private func removeDownloads(_ notification: Notification) {
        if let chapters = notification.object as? [ChapterIdentifier] {
            for chapter in chapters {
                downloadProgress.removeValue(forKey: chapter.chapterKey)
                downloadStatus[chapter.chapterKey] = DownloadStatus.none
            }
        } else if
            let manga = notification.object as? MangaIdentifier,
            manga == self.manga.identifier
        { // all chapters
            downloadProgress = [:]
            downloadStatus = [:]
        }
    }

    private func sortedChapters() -> [AidokuRunner.Chapter] {
        guard let chapters = manga.chapters, !chapters.isEmpty else {
            return []
        }
        return switch chapterSortOption {
            case .sourceOrder:
                chapterSortAscending ? chapters.reversed() : chapters
            case .chapter:
                if chapterSortAscending {
                    chapters.sorted(by: { $0.chapterNumber ?? -1 < $1.chapterNumber ?? -1 })
                } else {
                    chapters.sorted(by: { $0.chapterNumber ?? -1 > $1.chapterNumber ?? -1 })
                }
            case .uploadDate:
                if chapterSortAscending {
                    chapters.sorted(by: { $0.dateUploaded ?? .distantPast < $1.dateUploaded ?? .distantPast })
                } else {
                    chapters.sorted(by: { $0.dateUploaded ?? .distantPast > $1.dateUploaded ?? .distantPast })
                }
        }
    }

    private func filteredChapters() -> [AidokuRunner.Chapter] {
        var chapters = sortedChapters()

        // filter by language and scanlators
        if chapterLangFilter != nil || !chapterScanlatorFilter.isEmpty {
            chapters = chapters.filter { chapter in
                let cond1 = if let chapterLangFilter {
                    chapter.language == chapterLangFilter
                } else {
                    true
                }
                let cond2 = if !chapterScanlatorFilter.isEmpty  {
                    if let chapterScanlators = chapter.scanlators, !chapterScanlators.isEmpty {
                        chapterScanlatorFilter.contains(where: chapterScanlators.contains)
                    } else {
                        chapterScanlatorFilter.contains("")
                    }
                } else {
                    true
                }
                return cond1 && cond2
            }
        }

        for filter in chapterFilters {
            switch filter.type {
                case .downloaded:
                    chapters = chapters.filter {
                        let downloaded = !DownloadManager.shared.isChapterDownloaded(
                            chapter: .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key)
                        )
                        return filter.exclude ? downloaded : !downloaded
                    }
                case .unread:
                    chapters = chapters.filter {
                        let isCompleted = self.readingHistory[$0.id]?.0 == -1
                        return filter.exclude ? isCompleted : !isCompleted
                    }
                case .locked:
                    chapters = chapters.filter {
                        filter.exclude ? !$0.locked : $0.locked
                    }
            }
        }

        return chapters
    }

    enum ChapterResult: Equatable {
        case none
        case allRead
        case allLocked
        case chapter(AidokuRunner.Chapter)
    }

    private func getNextChapter() -> ChapterResult {
        guard !chapters.isEmpty else { return .none }

        let chapter = MangaManager.shared.getNextChapter(
            manga: manga,
            chapters: chapters,
            readingHistory: readingHistory,
            sortAscending: chapterSortAscending
        )

        if let chapter {
            return .chapter(chapter)
        }
        if !chapters.contains(where: { !$0.locked }) {
            return .allLocked
        }
        return .allRead
    }

    private func updateReadButton() {
        let nextChapter = getNextChapter()
        switch nextChapter {
            case .none:
                self.nextChapter = nil
                readingInProgress = false
                allChaptersRead = false
                allChaptersLocked = false
            case .allRead:
                allChaptersRead = true
                allChaptersLocked = false
            case .allLocked:
                allChaptersLocked = true
            case .chapter(let nextChapter):
                allChaptersRead = false
                allChaptersLocked = false
                readingInProgress = readingHistory[nextChapter.id]?.date ?? 0 > 0
                self.nextChapter = nextChapter
        }
    }

    private func generateChapterFlags() -> Int {
        var flags: Int = 0
        if chapterSortAscending {
            flags |= ChapterFlagMask.sortAscending
        }
        flags |= chapterSortOption.rawValue << 1
        for filter in chapterFilters {
            switch filter.type {
                case .downloaded:
                    flags |= ChapterFlagMask.downloadFilterEnabled
                    if filter.exclude {
                        flags |= ChapterFlagMask.downloadFilterExcluded
                    }
                case .unread:
                    flags |= ChapterFlagMask.unreadFilterEnabled
                    if filter.exclude {
                        flags |= ChapterFlagMask.unreadFilterExcluded
                    }
                case .locked:
                    flags |= ChapterFlagMask.lockedFilterEnabled
                    if filter.exclude {
                        flags |= ChapterFlagMask.lockedFilterExcluded
                    }
            }
        }
        return flags
    }

    private func saveFilters() async {
        let manga = manga.toOld()
        manga.chapterFlags = generateChapterFlags()
        manga.langFilter = chapterLangFilter
        manga.scanlatorFilter = chapterScanlatorFilter
        await CoreDataManager.shared.updateMangaDetails(manga: manga)
        NotificationCenter.default.post(name: .filteredChapters, object: manga.identifier)
    }
}
