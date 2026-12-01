//
//  LibraryIndexStore.swift
//  Aidoku
//
//  Maintains a lightweight persistent index for every manga in the library
//  to enable fast duplicate title detection and reading progress tracking.
//

import AidokuRunner
import CoreData
import Foundation

struct LibraryMangaIndexEntry: Codable, Hashable, Sendable, Identifiable {
    var id: String { key }
    var key: String { "\(sourceId)::\(mangaId)" }

    var sourceId: String
    var mangaId: String
    var title: String
    var normalizedTitle: String
    var author: String?
    var cover: String?
    var url: String?
    var categories: [String]
    var dateAdded: Date
    var lastOpened: Date
    var lastRead: Date?

    // Latest reading record summary for quick lookup and sync
    var latestChapterId: String?
    var latestChapterTitle: String?
    var latestChapterNumber: Float?
    var latestVolumeNumber: Float?
    var latestReadPage: Int?
    var latestReadTotal: Int?
    var latestReadCompleted: Bool?
    var latestReadDate: Date?
    var updatedAtMs: Int64

    var identifier: MangaIdentifier {
        .init(sourceKey: sourceId, mangaKey: mangaId)
    }
}

actor LibraryIndexStore {
    static let shared = LibraryIndexStore()

    private static let fileUrl = FileManager.default.applicationSupportDirectory
        .appendingPathComponent("library_index_v1.json")

    private var entriesByKey: [String: LibraryMangaIndexEntry] = [:]
    private var loaded = false

    private init() {}

    nonisolated static func normalizeTitle(_ title: String) -> String {
        let simplified = title.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? title
        var normalized = simplified.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Strip trailing bracketed annotations like "(全彩)", "[完结]", "【高清】" when a core title remains
        let bracketSuffixPattern = #"\s*[\(\[【][^\)】\]]+[\)\]】]\s*$"#
        while let range = normalized.range(of: bracketSuffixPattern, options: .regularExpression) {
            let candidate = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { break }
            normalized = candidate
        }

        // Strip common trailing status suffixes like " - 完结" / " - 连载中"
        let statusSuffixPattern = #"\s*[-–—]\s*(完结|已完结|连载中|未完|completed|ongoing)\s*$"#
        if let range = normalized.range(of: statusSuffixPattern, options: .regularExpression) {
            let candidate = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                normalized = candidate
            }
        }

        return normalized.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    nonisolated static func makeKey(sourceId: String, mangaId: String) -> String {
        "\(sourceId)::\(mangaId)"
    }

    private func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        if
            let data = try? Data(contentsOf: Self.fileUrl),
            let decoded = try? JSONDecoder().decode([String: LibraryMangaIndexEntry].self, from: data)
        {
            entriesByKey = decoded
        } else {
            await rebuildFromCoreData()
        }
    }

    private func persist() {
        Self.fileUrl.deletingLastPathComponent().createDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(entriesByKey) {
            try? data.write(to: Self.fileUrl, options: .atomic)
        }
    }

    func ensureLoaded() async {
        await loadIfNeeded()
    }

    @discardableResult
    func rebuildFromCoreData() async -> [LibraryMangaIndexEntry] {
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let built: [String: LibraryMangaIndexEntry] = await CoreDataManager.shared.container.performBackgroundTask { context in
            let libraryObjects = CoreDataManager.shared.getLibraryManga(context: context)
            let historyObjects = CoreDataManager.shared.getHistory(context: context)

            // Group latest history by manga key
            var latestHistoryByManga: [String: HistoryObject] = [:]
            for history in historyObjects {
                let mKey = Self.makeKey(sourceId: history.sourceId, mangaId: history.mangaId)
                let newDate = history.dateRead ?? Date.distantPast
                if let existing = latestHistoryByManga[mKey] {
                    let oldDate = existing.dateRead ?? Date.distantPast
                    if newDate > oldDate {
                        latestHistoryByManga[mKey] = history
                    }
                } else {
                    latestHistoryByManga[mKey] = history
                }
            }

            var result: [String: LibraryMangaIndexEntry] = [:]
            for lib in libraryObjects {
                guard let manga = lib.manga else { continue }
                let mKey = Self.makeKey(sourceId: manga.sourceId, mangaId: manga.id)
                let categories = (lib.categories?.allObjects as? [CategoryObject])?
                    .compactMap(\.title)
                    .sorted() ?? []
                let latestHistory = latestHistoryByManga[mKey]
                let latestChapter = latestHistory?.chapter

                let entry = LibraryMangaIndexEntry(
                    sourceId: manga.sourceId,
                    mangaId: manga.id,
                    title: manga.title,
                    normalizedTitle: Self.normalizeTitle(manga.title),
                    author: manga.author,
                    cover: manga.cover,
                    url: manga.url,
                    categories: categories,
                    dateAdded: lib.dateAdded,
                    lastOpened: lib.lastOpened,
                    lastRead: lib.lastRead,
                    latestChapterId: latestHistory?.chapterId,
                    latestChapterTitle: latestChapter?.title,
                    latestChapterNumber: latestChapter?.chapter?.floatValue,
                    latestVolumeNumber: latestChapter?.volume?.floatValue,
                    latestReadPage: latestHistory.map { Int($0.progress) },
                    latestReadTotal: latestHistory.map { Int($0.total) },
                    latestReadCompleted: latestHistory?.completed,
                    latestReadDate: latestHistory?.dateRead,
                    updatedAtMs: nowMs
                )
                result[mKey] = entry
            }
            return result
        }

        // Preserve earlier timestamps if content did not change
        var merged: [String: LibraryMangaIndexEntry] = [:]
        for (k, var entry) in built {
            if let old = entriesByKey[k],
               old.title == entry.title,
               old.categories == entry.categories,
               old.latestChapterId == entry.latestChapterId,
               old.latestReadPage == entry.latestReadPage,
               old.latestReadCompleted == entry.latestReadCompleted,
               old.lastRead == entry.lastRead
            {
                entry.updatedAtMs = old.updatedAtMs
            }
            merged[k] = entry
        }
        entriesByKey = merged
        loaded = true
        persist()
        return Array(entriesByKey.values)
    }

    func allEntries() async -> [LibraryMangaIndexEntry] {
        await loadIfNeeded()
        return Array(entriesByKey.values)
    }

    func findDuplicates(forTitle title: String, excluding mangaId: MangaIdentifier) async -> [LibraryMangaIndexEntry] {
        await loadIfNeeded()
        let normalized = Self.normalizeTitle(title)
        guard !normalized.isEmpty else { return [] }

        // Cross-check live CoreData library so any recent changes are reflected immediately
        let liveMatches: [LibraryMangaIndexEntry] = await CoreDataManager.shared.container.performBackgroundTask { context in
            let libraryObjects = CoreDataManager.shared.getLibraryManga(context: context)
            return libraryObjects.compactMap { lib -> LibraryMangaIndexEntry? in
                guard let manga = lib.manga else { return nil }
                let entryId = MangaIdentifier(sourceKey: manga.sourceId, mangaKey: manga.id)
                guard entryId != mangaId else { return nil }
                guard Self.normalizeTitle(manga.title) == normalized else { return nil }
                let categories = (lib.categories?.allObjects as? [CategoryObject])?
                    .compactMap(\.title)
                    .sorted() ?? []
                return LibraryMangaIndexEntry(
                    sourceId: manga.sourceId,
                    mangaId: manga.id,
                    title: manga.title,
                    normalizedTitle: normalized,
                    author: manga.author,
                    cover: manga.cover,
                    url: manga.url,
                    categories: categories,
                    dateAdded: lib.dateAdded,
                    lastOpened: lib.lastOpened,
                    lastRead: lib.lastRead,
                    updatedAtMs: Int64((Date().timeIntervalSince1970 * 1000).rounded())
                )
            }
        }

        if !liveMatches.isEmpty {
            return liveMatches
        }

        return entriesByKey.values.filter {
            $0.normalizedTitle == normalized && $0.identifier != mangaId
        }
    }

    func findBestProgressMatch(forTitle title: String, excluding mangaId: MangaIdentifier) async -> LibraryMangaIndexEntry? {
        let matches = await findDuplicates(forTitle: title, excluding: mangaId)
        let withProgress = matches.compactMap { match -> LibraryMangaIndexEntry? in
            // Prefer full entry from entriesByKey which carries latestChapter* fields
            let full = entriesByKey[match.key] ?? match
            guard full.latestChapterId != nil || full.latestChapterNumber != nil || full.latestVolumeNumber != nil else {
                return nil
            }
            return full
        }
        return withProgress.max { lhs, rhs in
            let lhsCh = lhs.latestChapterNumber ?? -1
            let rhsCh = rhs.latestChapterNumber ?? -1
            if lhsCh != rhsCh { return lhsCh < rhsCh }
            return (lhs.latestReadDate ?? .distantPast) < (rhs.latestReadDate ?? .distantPast)
        }
    }

    func recordAdded(manga: AidokuRunner.Manga, categories: [String] = []) async {
        await loadIfNeeded()
        let key = Self.makeKey(sourceId: manga.sourceKey, mangaId: manga.key)
        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        var entry = entriesByKey[key] ?? LibraryMangaIndexEntry(
            sourceId: manga.sourceKey,
            mangaId: manga.key,
            title: manga.title,
            normalizedTitle: Self.normalizeTitle(manga.title),
            author: manga.authors.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") },
            cover: manga.cover,
            url: manga.url?.absoluteString,
            categories: categories.sorted(),
            dateAdded: now,
            lastOpened: now,
            lastRead: nil,
            updatedAtMs: nowMs
        )
        entry.title = manga.title
        entry.normalizedTitle = Self.normalizeTitle(manga.title)
        entry.cover = manga.cover ?? entry.cover
        if !categories.isEmpty {
            entry.categories = categories.sorted()
        }
        entry.updatedAtMs = nowMs
        entriesByKey[key] = entry
        persist()
    }

    func recordCategories(mangaId: MangaIdentifier, categories: [String]) async {
        await loadIfNeeded()
        let key = Self.makeKey(sourceId: mangaId.sourceKey, mangaId: mangaId.mangaKey)
        guard var entry = entriesByKey[key] else {
            _ = await rebuildFromCoreData()
            return
        }
        entry.categories = categories.sorted()
        entry.updatedAtMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        entriesByKey[key] = entry
        persist()
    }

    func recordRemoved(mangaIds: [MangaIdentifier]) async {
        await loadIfNeeded()
        for id in mangaIds {
            entriesByKey.removeValue(forKey: Self.makeKey(sourceId: id.sourceKey, mangaId: id.mangaKey))
        }
        persist()
    }

    func recordReadingProgress(
        mangaId: MangaIdentifier,
        chapterId: String,
        chapterTitle: String?,
        chapterNumber: Float?,
        volumeNumber: Float?,
        progress: Int,
        total: Int?,
        completed: Bool,
        dateRead: Date
    ) async {
        await loadIfNeeded()
        let key = Self.makeKey(sourceId: mangaId.sourceKey, mangaId: mangaId.mangaKey)
        guard var entry = entriesByKey[key] else { return }
        entry.lastRead = dateRead
        entry.latestChapterId = chapterId
        entry.latestChapterTitle = chapterTitle
        entry.latestChapterNumber = chapterNumber
        entry.latestVolumeNumber = volumeNumber
        entry.latestReadPage = progress
        if let total {
            entry.latestReadTotal = total
        }
        entry.latestReadCompleted = completed
        entry.latestReadDate = dateRead
        entry.updatedAtMs = Int64((dateRead.timeIntervalSince1970 * 1000).rounded())
        entriesByKey[key] = entry
        persist()
    }

    func duplicateTitleGroups() async -> [[LibraryMangaIndexEntry]] {
        await loadIfNeeded()
        let grouped = Dictionary(grouping: entriesByKey.values.filter { !$0.normalizedTitle.isEmpty }, by: \.normalizedTitle)
        return grouped.values
            .filter { $0.count > 1 }
            .sorted { ($0.first?.title ?? "") < ($1.first?.title ?? "") }
    }

    func stats() async -> (mangaCount: Int, duplicateGroupCount: Int, withHistoryCount: Int) {
        await loadIfNeeded()
        let entries = Array(entriesByKey.values)
        let dupGroups = Dictionary(grouping: entries.filter { !$0.normalizedTitle.isEmpty }, by: \.normalizedTitle)
            .values
            .filter { $0.count > 1 }
            .count
        let withHistory = entries.filter { $0.latestChapterId != nil }.count
        return (entries.count, dupGroups, withHistory)
    }
}
