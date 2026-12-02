//
//  CoreDataManager+History.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/14/22.
//

import CoreData

extension CoreDataManager {
    /// Remove all history objects.
    func clearHistory(context: NSManagedObjectContext) {
        clear(request: HistoryObject.fetchRequest(), context: context)
    }

    /// Remove all history objects from manga not in library
    func clearHistoryExcludingLibrary(context: NSManagedObjectContext) {
        let request = HistoryObject.fetchRequest()

        let pairPredicates = self.getLibraryManga(context: context).compactMap { mangaObj -> NSCompoundPredicate? in
            guard
                let mangaId = mangaObj.manga?.id,
                let sourceId = mangaObj.manga?.sourceId
            else {
                return nil
            }
            return NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "mangaId == %@", mangaId),
                NSPredicate(format: "sourceId == %@", sourceId)
            ])
        }

        let excludePredicate: NSPredicate
        if pairPredicates.isEmpty {
            // if nothing in library, don't exclude anything
            excludePredicate = NSPredicate(value: true)
        } else {
            // NOT ((mangaId == a AND sourceId == b) OR (mangaId == c AND sourceId == d) OR ...)
            let orPredicate = NSCompoundPredicate(orPredicateWithSubpredicates: pairPredicates)
            excludePredicate = NSCompoundPredicate(notPredicateWithSubpredicate: orPredicate)
        }

        request.predicate = excludePredicate
        clear(request: request, context: context)
    }

    /// Gets all history objects.
    func getHistory(context: NSManagedObjectContext) -> [HistoryObject] {
        (try? context.fetch(HistoryObject.fetchRequest())) ?? []
    }

    /// Get history objects for a source.
    func getHistory(
        sourceKey: String,
        context: NSManagedObjectContext
    ) -> [HistoryObject] {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(format: "sourceId == %@", sourceKey)
        return (try? context.fetch(request)) ?? []
    }

    /// Get a particular history object.
    func getHistory(
        chapterId: ChapterIdentifier,
        context: NSManagedObjectContext
    ) -> HistoryObject? {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "chapterId == %@ AND mangaId == %@ AND sourceId == %@",
            chapterId.chapterKey, chapterId.mangaKey, chapterId.sourceKey
        )
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// Gets sorted history objects.
    func getRecentHistory(limit: Int, offset: Int, context: NSManagedObjectContext) -> [HistoryObject] {
        let request = HistoryObject.fetchRequest()
        request.sortDescriptors = [
            NSSortDescriptor(key: "dateRead", ascending: false),
            NSSortDescriptor(key: "chapter.chapter", ascending: false)
        ]
        request.fetchLimit = limit
        request.fetchOffset = offset
        return (try? context.fetch(request)) ?? []
    }

    /// Check if history exists for a chapter.
    func hasHistory(
        chapterId: ChapterIdentifier,
        context: NSManagedObjectContext
    ) -> Bool {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "chapterId == %@ AND mangaId == %@ AND sourceId == %@",
            chapterId.chapterKey, chapterId.mangaKey, chapterId.sourceKey
        )
        request.fetchLimit = 1
        return (try? context.count(for: request)) ?? 0 > 0
    }

    /// Check if history exists for a manga.
    func hasHistory(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> Bool {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "mangaId == %@ AND sourceId == %@",
            mangaId.mangaKey, mangaId.sourceKey
        )
        request.fetchLimit = 1
        return (try? context.count(for: request)) ?? 0 > 0
    }

    /// Removes history for manga.
    func removeHistory(mangaId: MangaIdentifier, context: NSManagedObjectContext) {
        let history = getHistoryForManga(mangaId: mangaId, context: context)
        for item in history {
            context.delete(item)
        }
    }

    func removeHistory(chapterIds: [ChapterIdentifier]) async {
        await container.performBackgroundTask { context in
            do {
                for chapterId in chapterIds {
                    if let object = self.getHistory(
                        chapterId: chapterId,
                        context: context
                    ) {
                        context.delete(object)
                    }
                }
                try context.save()
            } catch {
                LogManager.logger.error("CoreDataManager.removeHistory(sourceId:mangaId:chapterIds:): \(error.localizedDescription)")
            }
        }
    }

    func getOrCreateHistory(
        chapterId: ChapterIdentifier,
        context: NSManagedObjectContext
    ) -> HistoryObject {
        if let historyObject = getHistory(
            chapterId: chapterId,
            context: context
        ) {
            return historyObject
        }
        let historyObject = HistoryObject(context: context)
        historyObject.sourceId = chapterId.sourceKey
        historyObject.mangaId = chapterId.mangaKey
        historyObject.chapterId = chapterId.chapterKey
        if let chapterObject = self.getChapter(chapterId: chapterId, context: context) {
            historyObject.chapter = chapterObject
        }
        return historyObject
    }

    /// Get history objects for a manga.
    func getHistoryForManga(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> [HistoryObject] {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "mangaId == %@ AND sourceId == %@",
            mangaId.mangaKey, mangaId.sourceKey
        )
        return (try? context.fetch(request)) ?? []
    }

    // format: [chapterId: (page (-1 if completed), read date)]
    func getReadingHistory(mangaId: MangaIdentifier) async -> [String: (page: Int, date: Int)] {
        await container.performBackgroundTask { context in
            let objects = self.getHistoryForManga(mangaId: mangaId, context: context)

            var needsSave = false
            var historyDict: [String: (page: Int, date: Int)] = [:]

            let inLibrary = self.hasLibraryManga(mangaId: mangaId, context: context)

            for history in objects {
                // remove duplicate read history objects for the same chapter
                if historyDict[history.chapterId] != nil {
                    needsSave = true
                    context.delete(history)
                    continue
                }
                // link history to chapter if link is missing
                if inLibrary && history.chapter == nil {
                    if let chapter = self.getChapter(
                        chapterId: .init(
                            sourceKey: mangaId.sourceKey,
                            mangaKey: mangaId.mangaKey,
                            chapterKey: history.chapterId
                        ),
                        context: context
                    ) {
                        history.chapter = chapter
                        needsSave = true
                    }
                }
                historyDict[history.chapterId] = (
                    history.completed ? -1 : Int(history.progress),
                    Int(history.dateRead?.timeIntervalSince1970 ?? -1)
                )
            }

            if needsSave {
                try? context.save()
            }

            return historyDict
        }
    }

    @MainActor
    func getProgress(chapterId: ChapterIdentifier) -> (completed: Bool, progress: Int?) {
        getProgress(chapterId: chapterId, context: context)
    }

    /// Get current completion status and page progress for chapter
    func getProgress(
        chapterId: ChapterIdentifier,
        context: NSManagedObjectContext
    ) -> (completed: Bool, progress: Int?) {
        let historyObject = getHistory(chapterId: chapterId, context: context)
        return (historyObject?.completed ?? false, (historyObject?.progress).flatMap(Int.init))
    }

    /// Set page progress for a chapter and creates a history object if it doesn't already exist.
    func setProgress(
        _ progress: Int,
        chapterId: ChapterIdentifier,
        totalPages: Int? = nil,
        scrollPosition: Double? = nil,
        dateRead: Date? = nil,
        completed: Bool? = nil,
        context: NSManagedObjectContext
    ) {
        let historyObject = self.getOrCreateHistory(
            chapterId: chapterId,
            context: context
        )
        historyObject.progress = Int16(progress)
        historyObject.dateRead = dateRead ?? Date()
        if let totalPages {
            historyObject.total = Int16(totalPages)
        }
        if let scrollPosition {
            historyObject.scrollPosition = NSNumber(value: scrollPosition)
        }
        if let completed {
            historyObject.completed = completed
        }
    }

    /// Marks chapters as completed.
    @discardableResult
    func setCompleted(
        chapterIds: [ChapterIdentifier],
        date: Date = Date(),
        context: NSManagedObjectContext
    ) -> Bool {
        var success = false
        for chapterId in chapterIds {
            let historyObject = self.getOrCreateHistory(
                chapterId: chapterId,
                context: context
            )
            guard !historyObject.completed else { continue }
            historyObject.completed = true
            historyObject.dateRead = date
            success = true
        }
        return success
    }

    /// Check if history exists for a manga.
    func getEarliestReadDate(mangaId: MangaIdentifier, context: NSManagedObjectContext) -> Date? {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "mangaId == %@ AND sourceId == %@ AND completed == true",
            mangaId.mangaKey, mangaId.sourceKey
        )
        request.fetchLimit = 1
        request.sortDescriptors = [NSSortDescriptor(key: "dateRead", ascending: true)]
        let result = (try? context.fetch(request))?.first
        return result?.dateRead
    }

    /// Get the highest read number (chapter or volume) based on forced mode for a manga.
    func getHighestReadNumber(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> Float? {
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(
            format: "mangaId == %@ AND sourceId == %@ AND completed == true",
            mangaId.mangaKey, mangaId.sourceKey
        )
        request.fetchLimit = 1

        let key = "Manga.chapterDisplayMode.\(mangaId.description)"
        let displayMode: ChapterTitleDisplayMode = if mangaId.sourceKey.hasPrefix(KomgaSourceRunner.sourceKeyPrefix) {
            UserDefaults.standard.bool(forKey: "\(mangaId.sourceKey).useChapters") ? .chapter : .volume
        } else {
            .init(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .default
        }
        switch displayMode {
            case .default:
                // Default mode: return highest chapter number
                request.sortDescriptors = [NSSortDescriptor(key: "chapter.chapter", ascending: false)]
                let result = (try? context.fetch(request))?.first
                return result?.chapter?.chapter?.floatValue
            case .chapter:
                // Forced chapter mode: return highest chapter number, fallback to volume as chapter
                request.sortDescriptors = [NSSortDescriptor(key: "chapter.chapter", ascending: false)]
                let result = (try? context.fetch(request))?.first
                if let chapter = result?.chapter?.chapter?.floatValue, chapter > 0 {
                    return chapter
                } else if let volume = result?.chapter?.volume?.floatValue {
                    return volume // Use volume number as chapter
                }
            case .volume:
                // Forced volume mode: return highest volume number, fallback to chapter as volume
                request.sortDescriptors = [NSSortDescriptor(key: "chapter.volume", ascending: false)]
                let result = (try? context.fetch(request))?.first
                if let volume = result?.chapter?.volume?.floatValue, volume > 0 {
                    return volume
                } else if let chapter = result?.chapter?.chapter?.floatValue {
                    return chapter // Use chapter number as volume
                }
        }

        return nil
    }

    /// Merge reading progress from `sourceMangaId` into `targetMangaId`, preserving higher chapter progress.
    @discardableResult
    func mergeReadingProgress(
        from sourceMangaId: MangaIdentifier,
        to targetMangaId: MangaIdentifier
    ) async -> Int {
        guard sourceMangaId != targetMangaId else { return 0 }
        return await container.performBackgroundTask { context in
            let sourceHistories = self.getHistoryForManga(mangaId: sourceMangaId, context: context)
            let sourceLibrary = self.getLibraryManga(mangaId: sourceMangaId, context: context)
            guard !sourceHistories.isEmpty || sourceLibrary?.lastRead != nil else { return 0 }

            let sourceChapters = Dictionary(
                grouping: self.getChapters(mangaId: sourceMangaId, context: context),
                by: \.id
            ).compactMapValues(\.first)
            let targetChapters = self.getChapters(mangaId: targetMangaId, context: context)
            guard !targetChapters.isEmpty else { return 0 }

            var highestCompletedChapter: Float?
            var highestCompletedVolume: Float?
            var highestPartialChapter: (chapter: Float, history: HistoryObject)?
            var latestSourceDate: Date?
            var sourceByChapterId: [String: HistoryObject] = [:]

            for history in sourceHistories {
                sourceByChapterId[history.chapterId] = history
                if let date = history.dateRead, date > (latestSourceDate ?? .distantPast) {
                    latestSourceDate = date
                }
                let chapterObj = history.chapter ?? sourceChapters[history.chapterId]
                let chapterNum = chapterObj?.chapter?.floatValue
                let volumeNum = chapterObj?.volume?.floatValue
                if history.completed {
                    if let chapterNum {
                        highestCompletedChapter = max(highestCompletedChapter ?? -.greatestFiniteMagnitude, chapterNum)
                    } else if let volumeNum {
                        highestCompletedVolume = max(highestCompletedVolume ?? -.greatestFiniteMagnitude, volumeNum)
                    }
                } else if history.progress > 0, let chapterNum {
                    let currentBest = highestPartialChapter?.chapter ?? -.greatestFiniteMagnitude
                    if chapterNum > currentBest {
                        highestPartialChapter = (chapterNum, history)
                    }
                }
            }

            var updatedCount = 0
            for targetChapter in targetChapters {
                let targetChapterId = ChapterIdentifier(
                    sourceKey: targetMangaId.sourceKey,
                    mangaKey: targetMangaId.mangaKey,
                    chapterKey: targetChapter.id
                )
                let existing = self.getHistory(chapterId: targetChapterId, context: context)
                let targetChapNum = targetChapter.chapter?.floatValue
                let targetVolNum = targetChapter.volume?.floatValue

                if let directSource = sourceByChapterId[targetChapter.id] {
                    if self.applyMergedHistory(
                        source: directSource,
                        targetChapter: targetChapter,
                        targetChapterId: targetChapterId,
                        existing: existing,
                        context: context
                    ) {
                        updatedCount += 1
                    }
                    continue
                }

                if let highestCompletedChapter, let targetChapNum, targetChapNum <= highestCompletedChapter {
                    if self.markMergedChapterCompleted(
                        targetChapter: targetChapter,
                        targetChapterId: targetChapterId,
                        existing: existing,
                        fallbackDate: latestSourceDate,
                        context: context
                    ) {
                        updatedCount += 1
                    }
                } else if
                    let highestCompletedVolume,
                    targetChapNum == nil,
                    let targetVolNum,
                    targetVolNum <= highestCompletedVolume
                {
                    if self.markMergedChapterCompleted(
                        targetChapter: targetChapter,
                        targetChapterId: targetChapterId,
                        existing: existing,
                        fallbackDate: latestSourceDate,
                        context: context
                    ) {
                        updatedCount += 1
                    }
                } else if
                    let partial = highestPartialChapter,
                    let targetChapNum,
                    abs(targetChapNum - partial.chapter) < 0.001,
                    self.applyMergedHistory(
                        source: partial.history,
                        targetChapter: targetChapter,
                        targetChapterId: targetChapterId,
                        existing: existing,
                        context: context
                    )
                {
                    updatedCount += 1
                }
            }

            if let targetLibrary = self.getLibraryManga(mangaId: targetMangaId, context: context) {
                let candidateDate = [sourceLibrary?.lastRead, latestSourceDate].compactMap { $0 }.max()
                if let candidateDate, candidateDate > (targetLibrary.lastRead ?? .distantPast) {
                    targetLibrary.lastRead = candidateDate
                }
            }

            if context.hasChanges {
                try? context.save()
            }
            return updatedCount
        }
    }

    private func applyMergedHistory(
        source: HistoryObject,
        targetChapter: ChapterObject,
        targetChapterId: ChapterIdentifier,
        existing: HistoryObject?,
        context: NSManagedObjectContext
    ) -> Bool {
        let shouldComplete = source.completed && !(existing?.completed ?? false)
        let hasHigherProgress = !(existing?.completed ?? false) && source.progress > (existing?.progress ?? 0)
        guard shouldComplete || hasHigherProgress else { return false }

        let historyObj = existing ?? getOrCreateHistory(chapterId: targetChapterId, context: context)
        historyObj.chapter = targetChapter
        if shouldComplete {
            historyObj.completed = true
        }
        historyObj.progress = max(historyObj.progress, source.progress)
        if source.total > 0 {
            historyObj.total = max(historyObj.total, source.total)
        }
        if let scroll = source.scrollPosition {
            historyObj.scrollPosition = scroll
        }
        if let srcDate = source.dateRead, srcDate > (historyObj.dateRead ?? .distantPast) {
            historyObj.dateRead = srcDate
        } else if historyObj.dateRead == nil {
            historyObj.dateRead = Date()
        }
        return true
    }

    private func markMergedChapterCompleted(
        targetChapter: ChapterObject,
        targetChapterId: ChapterIdentifier,
        existing: HistoryObject?,
        fallbackDate: Date?,
        context: NSManagedObjectContext
    ) -> Bool {
        guard !(existing?.completed ?? false) else { return false }
        let historyObj = existing ?? getOrCreateHistory(chapterId: targetChapterId, context: context)
        historyObj.chapter = targetChapter
        historyObj.completed = true
        if let fallbackDate, fallbackDate > (historyObj.dateRead ?? .distantPast) {
            historyObj.dateRead = fallbackDate
        } else if historyObj.dateRead == nil {
            historyObj.dateRead = Date()
        }
        return true
    }
}
