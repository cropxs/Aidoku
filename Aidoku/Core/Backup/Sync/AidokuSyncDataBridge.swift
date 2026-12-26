//
//  AidokuSyncDataBridge.swift
//  Aidoku
//
//  Bridges Aidoku's CoreData, SourceManager, UserDefaults, and LibraryIndexStore
//  with AidokuSyncPayload (used by both GitHub Cloud Sync and rewritten Local Backups).
//

import AidokuRunner
import CoreData
import Foundation

// MARK: - Sync Tombstones

struct SyncTombstoneState: Codable, Sendable {
    var library: [String: Int64] = [:]
    var categories: [String: Int64] = [:]
    var history: [String: Int64] = [:]
    var tracks: [String: Int64] = [:]
    var sourceLists: [String: Int64] = [:]
    var customSources: [String: Int64] = [:]
    var installedSources: [String: Int64] = [:]
}

actor SyncTombstoneStore {
    static let shared = SyncTombstoneStore()

    private static let fileUrl = FileManager.default.applicationSupportDirectory
        .appendingPathComponent("sync_tombstones_v1.json")

    private var state = SyncTombstoneState()
    private var loaded = false

    private init() {}

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: Self.fileUrl),
           let decoded = try? JSONDecoder().decode(SyncTombstoneState.self, from: data) {
            state = decoded
        }
    }

    private func persist() {
        Self.fileUrl.deletingLastPathComponent().createDirectory()
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: Self.fileUrl, options: .atomic)
        }
    }

    func snapshot(nowMs: Int64) -> SyncTombstoneState {
        loadIfNeeded()
        prune(cutoff: nowMs - AidokuSyncMerge.tombstoneTTLMs)
        return state
    }

    func replace(with merged: AidokuSyncPayload, nowMs: Int64) {
        loadIfNeeded()
        state = SyncTombstoneState(
            library: merged.libraryTombstones,
            categories: merged.categoryTombstones,
            history: merged.historyTombstones,
            tracks: merged.trackTombstones,
            sourceLists: merged.sourceListTombstones,
            customSources: merged.customSourceTombstones,
            installedSources: merged.installedSourceTombstones
        )
        prune(cutoff: nowMs - AidokuSyncMerge.tombstoneTTLMs)
        persist()
    }

    func recordLibraryRemoved(_ ids: [MangaIdentifier], nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        for id in ids {
            state.library["\(id.sourceKey)::\(id.mangaKey)"] = nowMs
        }
        persist()
    }

    func clearLibraryRemoved(_ id: MangaIdentifier) {
        loadIfNeeded()
        let key = "\(id.sourceKey)::\(id.mangaKey)"
        if state.library.removeValue(forKey: key) != nil {
            persist()
        }
    }

    func recordCategoryRemoved(_ title: String, nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        state.categories[title] = nowMs
        persist()
    }

    func clearCategoryRemoved(_ title: String) {
        loadIfNeeded()
        if state.categories.removeValue(forKey: title) != nil {
            persist()
        }
    }

    func recordHistoryRemoved(_ chapterIds: [ChapterIdentifier], nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        for id in chapterIds {
            state.history["\(id.sourceKey)::\(id.mangaKey)::\(id.chapterKey)"] = nowMs
        }
        persist()
    }

    func clearHistoryRemoved(_ chapterId: ChapterIdentifier) {
        loadIfNeeded()
        let key = "\(chapterId.sourceKey)::\(chapterId.mangaKey)::\(chapterId.chapterKey)"
        if state.history.removeValue(forKey: key) != nil {
            persist()
        }
    }

    func recordTrackRemoved(trackerId: String, mangaId: MangaIdentifier, nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        state.tracks["\(trackerId)::\(mangaId.sourceKey)::\(mangaId.mangaKey)"] = nowMs
        persist()
    }

    func recordSourceListRemoved(_ url: String, nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        state.sourceLists[url] = nowMs
        persist()
    }

    func clearSourceListRemoved(_ url: String) {
        loadIfNeeded()
        if state.sourceLists.removeValue(forKey: url) != nil {
            persist()
        }
    }

    func recordSourceRemoved(_ sourceKey: String, isCustom: Bool, nowMs: Int64 = SyncTombstoneStore.nowMs()) {
        loadIfNeeded()
        if isCustom {
            state.customSources[sourceKey] = nowMs
        } else {
            state.installedSources[sourceKey] = nowMs
        }
        persist()
    }

    func clearSourceRemoved(_ sourceKey: String) {
        loadIfNeeded()
        let a = state.customSources.removeValue(forKey: sourceKey) != nil
        let b = state.installedSources.removeValue(forKey: sourceKey) != nil
        if a || b { persist() }
    }

    private func prune(cutoff: Int64) {
        state.library = state.library.filter { $0.value >= cutoff }
        state.categories = state.categories.filter { $0.value >= cutoff }
        state.history = state.history.filter { $0.value >= cutoff }
        state.tracks = state.tracks.filter { $0.value >= cutoff }
        state.sourceLists = state.sourceLists.filter { $0.value >= cutoff }
        state.customSources = state.customSources.filter { $0.value >= cutoff }
        state.installedSources = state.installedSources.filter { $0.value >= cutoff }
    }

    nonisolated static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}

// MARK: - Settings Sync Tracker

@MainActor
final class SyncPrefsTracker {
    static let shared = SyncPrefsTracker()

    private let defaults = UserDefaults.standard
    private let timestampsKey = "Aidoku.sync.prefTimestamps"
    private var timestamps: [String: Int64] = [:]
    private var snapshot: [String: SyncPrefValue] = [:]
    var isApplyingRemote = false
    var onPrefChanged: (() -> Void)?

    private static let excludedExactKeys: Set<String> = [
        AppSettings.browse.sourceLists.key,
        AppSettings.general.icloudSync.key
    ]

    private static let excludedPrefixes: [String] = [
        "Flag",
        "Data",
        "Aidoku.sync.",
        "Aidoku.githubSync."
    ]

    private static let sensitiveKeywords = ["login", "password", "token", "auth", "cookie"]

    private init() {
        if let saved = defaults.dictionary(forKey: timestampsKey) as? [String: NSNumber] {
            timestamps = saved.mapValues { $0.int64Value }
        }
        snapshot = readCurrentValues(includeSensitive: true, sourceKeys: [])
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleDefaultsChange()
            }
        }
    }

    func exportPrefs(nowMs: Int64, includeSensitive: Bool, sourceKeys: [String]) -> [String: SyncPrefValue] {
        let current = readCurrentValues(includeSensitive: includeSensitive, sourceKeys: sourceKeys)
        var changed = false
        var out: [String: SyncPrefValue] = [:]
        for (key, var item) in current {
            if let existingTs = timestamps[key] {
                item.updatedAtMs = existingTs
            } else {
                timestamps[key] = nowMs
                item.updatedAtMs = nowMs
                changed = true
            }
            out[key] = item
        }
        if changed { saveTimestamps() }
        snapshot = readCurrentValues(includeSensitive: true, sourceKeys: sourceKeys)
        return out
    }

    func apply(_ prefs: [String: SyncPrefValue], includeSensitive: Bool, sourceKeys: [String]) {
        isApplyingRemote = true
        defer {
            snapshot = readCurrentValues(includeSensitive: true, sourceKeys: sourceKeys)
            saveTimestamps()
            isApplyingRemote = false
        }

        for (key, item) in prefs {
            guard isAllowedKey(key, includeSensitive: includeSensitive, sourceKeys: sourceKeys) else {
                continue
            }
            let currentTs = timestamps[key] ?? 0
            guard item.updatedAtMs > currentTs || defaults.object(forKey: key) == nil else {
                continue
            }
            timestamps[key] = item.updatedAtMs
            writeValue(item, forKey: key)
            if key == AppSettings.reader.horizontalScrubMode.key
                || key == AppSettings.reader.horizontalScrubSpeed.key
                || key == AppSettings.reader.verticalScrollMode.key
                || key == AppSettings.reader.preloadFullChapter.key {
                NotificationCenter.default.post(name: NSNotification.Name(key), object: nil)
            }
        }
    }

    private func handleDefaultsChange() {
        guard !isApplyingRemote else { return }
        let current = readCurrentValues(includeSensitive: true, sourceKeys: [])
        var changed = false
        let now = SyncTombstoneStore.nowMs()
        for (key, item) in current {
            let prev = snapshot[key]
            if prev?.kind != item.kind || prev?.value != item.value || prev?.arrayValue != item.arrayValue {
                timestamps[key] = now
                changed = true
            }
        }
        snapshot = current
        if changed {
            saveTimestamps()
            onPrefChanged?()
        }
    }

    private func isAllowedKey(_ key: String, includeSensitive: Bool, sourceKeys: [String]) -> Bool {
        if Self.excludedExactKeys.contains(key) { return false }
        if Self.excludedPrefixes.contains(where: { key.hasPrefix($0) }) { return false }
        if !includeSensitive && Self.sensitiveKeywords.contains(where: { key.lowercased().contains($0) }) {
            return false
        }
        if BackupManager.allowedSettingsPrefixes.contains(where: { key.hasPrefix($0) }) {
            return true
        }
        if sourceKeys.contains(where: { key.hasPrefix($0) }) {
            return true
        }
        return false
    }

    private func readCurrentValues(includeSensitive: Bool, sourceKeys: [String]) -> [String: SyncPrefValue] {
        let all = defaults.dictionaryRepresentation()
        var out: [String: SyncPrefValue] = [:]
        for (key, value) in all {
            guard isAllowedKey(key, includeSensitive: includeSensitive, sourceKeys: sourceKeys) else {
                continue
            }
            let ts = timestamps[key] ?? 0
            if let data = value as? Data {
                out[key] = SyncPrefValue(kind: .dataBase64, value: data.base64EncodedString(), updatedAtMs: ts)
            } else if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                out[key] = SyncPrefValue(kind: .bool, value: number.boolValue ? "1" : "0", updatedAtMs: ts)
            } else if let str = value as? String {
                out[key] = SyncPrefValue(kind: .string, value: str, updatedAtMs: ts)
            } else if let intVal = value as? Int {
                out[key] = SyncPrefValue(kind: .int, value: "\(intVal)", updatedAtMs: ts)
            } else if let doubleVal = value as? Double {
                out[key] = SyncPrefValue(kind: .double, value: String(doubleVal), updatedAtMs: ts)
            } else if let boolVal = value as? Bool {
                out[key] = SyncPrefValue(kind: .bool, value: boolVal ? "1" : "0", updatedAtMs: ts)
            } else if let arr = value as? [String] {
                out[key] = SyncPrefValue(kind: .stringArray, value: "", arrayValue: arr, updatedAtMs: ts)
            }
        }
        for (readerKey, defaultVal) in [
            (AppSettings.reader.horizontalScrubMode.key, AppSettings.reader.horizontalScrubMode.get().rawValue),
            (AppSettings.reader.horizontalScrubSpeed.key, AppSettings.reader.horizontalScrubSpeed.get().rawValue),
            (AppSettings.reader.verticalScrollMode.key, AppSettings.reader.verticalScrollMode.get().rawValue)
        ] where out[readerKey] == nil {
            let value = defaults.string(forKey: readerKey) ?? defaultVal
            out[readerKey] = SyncPrefValue(
                kind: .string,
                value: value,
                updatedAtMs: timestamps[readerKey] ?? 0
            )
        }
        let preloadKey = AppSettings.reader.preloadFullChapter.key
        if out[preloadKey] == nil {
            let preloadVal = AppSettings.reader.preloadFullChapter.get()
            out[preloadKey] = SyncPrefValue(
                kind: .bool,
                value: preloadVal ? "1" : "0",
                updatedAtMs: timestamps[preloadKey] ?? 0
            )
        }
        return out
    }

    private func writeValue(_ item: SyncPrefValue, forKey key: String) {
        switch item.kind {
            case .bool:
                defaults.set(item.value == "1" || item.value == "true", forKey: key)
            case .int:
                if let intVal = Int(item.value) {
                    defaults.set(intVal, forKey: key)
                }
            case .double:
                if let doubleVal = Double(item.value) {
                    defaults.set(doubleVal, forKey: key)
                }
            case .string:
                defaults.set(item.value, forKey: key)
            case .stringArray:
                if let arr = item.arrayValue {
                    defaults.set(arr, forKey: key)
                }
            case .dataBase64:
                if let data = Data(base64Encoded: item.value) {
                    defaults.set(data, forKey: key)
                }
        }
    }

    private func saveTimestamps() {
        defaults.set(timestamps.mapValues { NSNumber(value: $0) }, forKey: timestampsKey)
    }
}

// MARK: - Sync Data Bridge

enum AidokuSyncDataBridge {
    private static let preSyncSnapshotUrl = FileManager.default.applicationSupportDirectory
        .appendingPathComponent("pre_sync_snapshot_v2.aib")

    static var hasPreSyncSnapshot: Bool {
        preSyncSnapshotUrl.exists
    }

    static func savePreSyncSnapshot(includeSensitiveSettings: Bool = true) async {
        let nowMs = SyncTombstoneStore.nowMs()
        let payload = await exportPayload(nowMs: nowMs, includeSensitiveSettings: includeSensitiveSettings)
        let envelope = AidokuLocalBackupEnvelope(
            name: "Pre-Sync Snapshot",
            date: Date(),
            automatic: true,
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            payload: payload,
            sourcePackages: nil
        )
        if let data = try? AidokuSyncCodec.encodeLocalBackup(envelope) {
            preSyncSnapshotUrl.deletingLastPathComponent().createDirectory()
            try? data.write(to: preSyncSnapshotUrl, options: .atomic)
        }
    }

    static func restorePreSyncSnapshot() async -> Bool {
        guard let data = try? Data(contentsOf: preSyncSnapshotUrl),
              let snapshot = AidokuSyncCodec.decodeLocalBackup(data) else {
            return false
        }
        await applyPayload(snapshot.payload, overwriteExisting: true, includeSensitiveSettings: true)
        return true
    }

    static func exportPayload(
        nowMs: Int64,
        includeSensitiveSettings: Bool,
        cachedSourceRefs: [String: SyncInstalledSourceRef] = [:],
        previousPayload: AidokuSyncPayload? = nil
    ) async -> AidokuSyncPayload {
        let sourceListURLs = await SourceManager.shared.getSourceListURLs().map(\.absoluteString)
        let packagedSources = await SourcePackageArchiver.installedPackagedSources()
        let tombstones = await SyncTombstoneStore.shared.snapshot(nowMs: nowMs)
        let indexEntries = await LibraryIndexStore.shared.allEntries()
        let indexByKey = Dictionary(uniqueKeysWithValues: indexEntries.map { ($0.key, $0) })

        var payload = await CoreDataManager.shared.container.performBackgroundTask { context in
            var out = AidokuSyncPayload()

            // 1. Categories
            for cat in CoreDataManager.shared.getCategories(sorted: false, groupsOnly: false, context: context) {
                guard let title = cat.title, !title.isEmpty else { continue }
                let oldTs = previousPayload?.categories[title]?.updatedAtMs
                var item = SyncCategoryItem(
                    title: title,
                    sort: Int(cat.sort),
                    group: cat.group,
                    data: cat.data as? Data,
                    updatedAtMs: oldTs ?? nowMs
                )
                if let prev = previousPayload?.categories[title],
                   prev.sort == item.sort, prev.group == item.group, prev.data == item.data {
                    item.updatedAtMs = prev.updatedAtMs
                } else if oldTs != nil {
                    item.updatedAtMs = nowMs
                }
                out.categories[title] = item
            }

            // 2. History + lightweight chapter stubs ONLY for read/in-progress chapters
            for history in CoreDataManager.shared.getHistory(context: context) {
                let key = "\(history.sourceId)::\(history.mangaId)::\(history.chapterId)"
                let chapter = history.chapter
                let dateRead = history.dateRead ?? Date.distantPast
                let dateReadMs = max(Int64((dateRead.timeIntervalSince1970 * 1000).rounded()), 0)
                let prev = previousPayload?.history[key]
                var item = SyncHistoryItem(
                    sourceId: history.sourceId,
                    mangaId: history.mangaId,
                    chapterId: history.chapterId,
                    dateRead: dateRead,
                    progress: Int(history.progress),
                    total: Int(history.total),
                    scrollPosition: history.scrollPosition?.doubleValue,
                    completed: history.completed,
                    chapterTitle: chapter?.title,
                    chapterNumber: chapter?.chapter?.floatValue,
                    volumeNumber: chapter?.volume?.floatValue,
                    chapterLang: chapter?.lang,
                    chapterScanlator: chapter?.scanlator,
                    chapterUrl: chapter?.url,
                    chapterDateUploaded: chapter?.dateUploaded,
                    chapterSourceOrder: chapter.map { Int($0.sourceOrder) },
                    updatedAtMs: dateReadMs > 0 ? dateReadMs : (prev?.updatedAtMs ?? nowMs)
                )
                if let prev,
                   prev.progress == item.progress,
                   prev.completed == item.completed,
                   prev.scrollPosition == item.scrollPosition {
                    item.updatedAtMs = prev.updatedAtMs
                }
                out.history[key] = item
            }

            // 3. Library manga (full index + metadata, NO covers/image binaries, NO full chapter dumps)
            for lib in CoreDataManager.shared.getLibraryManga(context: context) {
                guard let manga = lib.manga else { continue }
                let key = "\(manga.sourceId)::\(manga.id)"
                let categories = (lib.categories?.allObjects as? [CategoryObject])?
                    .compactMap(\.title)
                    .sorted() ?? []
                let idx = indexByKey[key]
                let prev = previousPayload?.library[key]
                var item = SyncLibraryItem(
                    sourceId: manga.sourceId,
                    mangaId: manga.id,
                    title: manga.title,
                    normalizedTitle: LibraryIndexStore.normalizeTitle(manga.title),
                    author: manga.author,
                    artist: manga.artist,
                    desc: manga.desc,
                    tags: manga.tags,
                    cover: manga.cover,
                    url: manga.url,
                    status: Int(manga.status),
                    nsfw: Int(manga.nsfw),
                    viewer: Int(manga.viewer),
                    neverUpdate: manga.neverUpdate,
                    chapterFlags: Int(manga.chapterFlags),
                    langFilter: manga.langFilter,
                    scanlatorFilter: manga.scanlatorFilter,
                    editedKeys: Int(manga.editedKeys),
                    dateAdded: lib.dateAdded,
                    lastOpened: lib.lastOpened,
                    lastRead: lib.lastRead,
                    lastUpdated: lib.lastUpdated,
                    lastUpdatedChapters: lib.lastUpdatedChapters,
                    lastChapter: lib.lastChapter,
                    categories: categories,
                    latestChapterId: idx?.latestChapterId,
                    latestChapterTitle: idx?.latestChapterTitle,
                    latestChapterNumber: idx?.latestChapterNumber,
                    latestVolumeNumber: idx?.latestVolumeNumber,
                    latestReadPage: idx?.latestReadPage,
                    latestReadTotal: idx?.latestReadTotal,
                    latestReadCompleted: idx?.latestReadCompleted,
                    latestReadDate: idx?.latestReadDate,
                    updatedAtMs: idx?.updatedAtMs ?? prev?.updatedAtMs ?? nowMs
                )
                if let prev,
                   prev.title == item.title,
                   prev.categories == item.categories,
                   prev.lastRead == item.lastRead,
                   prev.chapterFlags == item.chapterFlags,
                   prev.langFilter == item.langFilter,
                   prev.scanlatorFilter == item.scanlatorFilter,
                   prev.latestChapterId == item.latestChapterId,
                   prev.latestReadPage == item.latestReadPage {
                    item.updatedAtMs = prev.updatedAtMs
                } else if prev != nil {
                    item.updatedAtMs = nowMs
                }
                out.library[key] = item
            }

            // 4. Trackers
            for track in CoreDataManager.shared.getTracks(context: context) {
                let trackKey = "\(track.trackerId ?? "")::\(track.sourceId ?? "")::\(track.mangaId ?? "")"
                let item = SyncTrackItem(
                    id: track.id ?? "",
                    trackerId: track.trackerId ?? "",
                    mangaId: track.mangaId ?? "",
                    sourceId: track.sourceId ?? "",
                    title: track.title,
                    chapterOffset: Int(track.chapterOffset),
                    updatedAtMs: previousPayload?.trackItems[trackKey]?.updatedAtMs ?? nowMs
                )
                out.trackItems[item.key] = item
            }

            // 5. Reading sessions
            for sessionObj in CoreDataManager.shared.getSessions(context: context) {
                guard let backupSession = BackupReadingSession(sessionObj),
                      backupSession.endDate > backupSession.startDate,
                      backupSession.pagesRead > 0 else {
                    continue
                }
                let item = SyncReadingSessionItem(
                    sourceId: backupSession.sourceId,
                    mangaId: backupSession.mangaId,
                    chapterId: backupSession.chapterId,
                    pagesRead: backupSession.pagesRead,
                    startDate: backupSession.startDate,
                    endDate: backupSession.endDate
                )
                out.readingSessions[item.key] = item
            }

            // 6. Vocabulary (text only)
            for vocabObj in CoreDataManager.shared.getVocab(sorted: false, context: context) {
                guard let entry = BackupVocabEntry(vocabObj) else { continue }
                let item = SyncVocabItem(
                    sourceId: entry.sourceId,
                    mangaId: entry.mangaId,
                    chapterId: entry.chapterId,
                    word: entry.word,
                    reading: entry.reading,
                    sentence: entry.sentence,
                    clozeOffset: entry.clozeOffset,
                    clozeText: entry.clozeText,
                    page: entry.page,
                    createdDate: entry.createdDate
                )
                out.vocabulary[item.key] = item
            }

            // 7. Custom built-in sources
            for src in CoreDataManager.shared.getSources(context: context) {
                guard let id = src.id, let config = src.customSource as? Data else { continue }
                let prev = previousPayload?.customSources[id]
                let ts = (prev?.config == config) ? (prev?.updatedAtMs ?? nowMs) : nowMs
                out.customSources[id] = SyncCustomSourceItem(
                    id: id,
                    apiVersion: src.apiVersion,
                    config: config,
                    updatedAtMs: ts
                )
            }

            return out
        }

        // 8. Source lists
        for url in sourceListURLs {
            payload.sourceLists[url] = previousPayload?.sourceLists[url] ?? nowMs
        }

        // 9. Installed .aix source packages (manifest + hash for cloud deduplication)
        for pkg in packagedSources {
            let cached = cachedSourceRefs[pkg.sourceKey] ?? previousPayload?.installedSources[pkg.sourceKey]
            let sameHash = cached?.sha256 == pkg.sha256
            payload.installedSources[pkg.sourceKey] = SyncInstalledSourceRef(
                id: pkg.sourceKey,
                apiVersion: pkg.apiVersion,
                name: pkg.name,
                version: pkg.version,
                sha256: pkg.sha256,
                gistId: sameHash ? cached?.gistId : nil,
                gistFileName: sameHash ? cached?.gistFileName : nil,
                byteCount: sameHash ? cached?.byteCount : nil,
                updatedAtMs: sameHash ? (cached?.updatedAtMs ?? nowMs) : nowMs
            )
        }

        // 10. Settings
        let allSourceKeys = Array(Set(payload.customSources.keys).union(payload.installedSources.keys))
        payload.prefs = await MainActor.run {
            SyncPrefsTracker.shared.exportPrefs(
                nowMs: nowMs,
                includeSensitive: includeSensitiveSettings,
                sourceKeys: allSourceKeys
            )
        }

        // 11. Tombstones
        payload.libraryTombstones = tombstones.library
        payload.categoryTombstones = tombstones.categories
        payload.historyTombstones = tombstones.history
        payload.trackTombstones = tombstones.tracks
        payload.sourceListTombstones = tombstones.sourceLists
        payload.customSourceTombstones = tombstones.customSources
        payload.installedSourceTombstones = tombstones.installedSources

        return payload
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func applyPayload(
        _ payload: AidokuSyncPayload,
        overwriteExisting: Bool,
        includeSensitiveSettings: Bool = true,
        sourcePackages: [String: Data]? = nil
    ) async {
        // 1. Source lists
        await SourceManager.shared.waitForSourceListsLoad()
        if overwriteExisting {
            await SourceManager.shared.clearSourceLists()
        } else {
            let currentLists = await SourceManager.shared.getSourceListURLs()
            for url in currentLists where payload.sourceListTombstones[url.absoluteString] != nil && payload.sourceLists[url.absoluteString] == nil {
                await SourceManager.shared.removeSourceList(url: url)
            }
        }
        let existingLists = await SourceManager.shared.getSourceListURLs()
        for urlStr in payload.sourceLists.keys.sorted() {
            guard let url = URL(string: urlStr), !existingLists.contains(url) else { continue }
            _ = await SourceManager.shared.addSourceList(url: url, allowUnavailable: true)
        }

        // 2. CoreData entities
        var needsReloadSources = false
        await CoreDataManager.shared.container.performBackgroundTask { context in
            if overwriteExisting {
                CoreDataManager.shared.clearLibrary(context: context)
                CoreDataManager.shared.clearCategories(context: context)
                CoreDataManager.shared.clearHistory(context: context)
                CoreDataManager.shared.clearTracks(context: context)
                CoreDataManager.shared.clearSessions(context: context)
                CoreDataManager.shared.clearVocab(context: context)
            }

            // Categories
            var categoryByTitle = Dictionary(
                CoreDataManager.shared.getCategories(sorted: false, groupsOnly: false, context: context)
                    .compactMap { cat in cat.title.map { ($0, cat) } },
                uniquingKeysWith: { first, _ in first }
            )
            if !overwriteExisting {
                for title in payload.categoryTombstones.keys where payload.categories[title] == nil {
                    if let cat = categoryByTitle.removeValue(forKey: title) {
                        context.delete(cat)
                    }
                }
            }
            for (title, item) in payload.categories {
                let obj = categoryByTitle[title] ?? CategoryObject(context: context)
                obj.title = item.title
                obj.sort = Int16(item.sort)
                obj.group = item.group
                obj.data = item.data as NSData?
                categoryByTitle[title] = obj
            }

            // Library & Manga
            if !overwriteExisting {
                for (key, _) in payload.libraryTombstones where payload.library[key] == nil {
                    let parts = key.components(separatedBy: "::")
                    if parts.count >= 2 {
                        let id = MangaIdentifier(sourceKey: parts[0], mangaKey: parts.dropFirst().joined(separator: "::"))
                        CoreDataManager.shared.removeManga(mangaId: id, context: context)
                        CoreDataManager.shared.removeChapters(mangaId: id, context: context)
                        CoreDataManager.shared.removeTracks(mangaId: id, context: context)
                    }
                }
            }

            for item in payload.library.values {
                let mangaId = MangaIdentifier(sourceKey: item.sourceId, mangaKey: item.mangaId)
                let mangaObj = CoreDataManager.shared.getManga(mangaId: mangaId, context: context) ?? MangaObject(context: context)
                mangaObj.id = item.mangaId
                mangaObj.sourceId = item.sourceId
                mangaObj.title = item.title
                mangaObj.author = item.author
                mangaObj.artist = item.artist
                mangaObj.desc = item.desc
                mangaObj.tags = item.tags
                mangaObj.cover = item.cover
                mangaObj.url = item.url
                mangaObj.status = Int16(item.status)
                mangaObj.nsfw = Int16(item.nsfw)
                mangaObj.viewer = Int16(item.viewer)
                mangaObj.neverUpdate = item.neverUpdate
                mangaObj.chapterFlags = Int16(item.chapterFlags)
                mangaObj.langFilter = item.langFilter
                mangaObj.scanlatorFilter = item.scanlatorFilter
                mangaObj.editedKeys = Int32(item.editedKeys)

                let libObj = mangaObj.libraryObject
                    ?? CoreDataManager.shared.getLibraryManga(mangaId: mangaId, context: context)
                    ?? LibraryMangaObject(context: context)
                libObj.manga = mangaObj
                libObj.dateAdded = item.dateAdded
                libObj.lastOpened = item.lastOpened
                libObj.lastRead = item.lastRead
                libObj.lastUpdated = item.lastUpdated
                libObj.lastUpdatedChapters = item.lastUpdatedChapters ?? item.lastUpdated
                libObj.lastChapter = item.lastChapter

                let matchedCategories = item.categories.compactMap { title -> CategoryObject? in
                    if let existing = categoryByTitle[title] { return existing }
                    let created = CategoryObject(context: context)
                    created.title = title
                    created.sort = 0
                    created.group = false
                    categoryByTitle[title] = created
                    return created
                }
                libObj.categories = NSSet(array: matchedCategories)
            }

            // History + lightweight chapter stubs
            if !overwriteExisting {
                for (key, _) in payload.historyTombstones where payload.history[key] == nil {
                    let parts = key.components(separatedBy: "::")
                    if parts.count >= 3 {
                        let cid = ChapterIdentifier(
                            sourceKey: parts[0],
                            mangaKey: parts[1],
                            chapterKey: parts.dropFirst(2).joined(separator: "::")
                        )
                        if let existing = CoreDataManager.shared.getHistory(chapterId: cid, context: context) {
                            context.delete(existing)
                        }
                    }
                }
            }

            for item in payload.history.values {
                let cid = ChapterIdentifier(sourceKey: item.sourceId, mangaKey: item.mangaId, chapterKey: item.chapterId)
                let historyObj = CoreDataManager.shared.getOrCreateHistory(chapterId: cid, context: context)
                historyObj.dateRead = item.dateRead
                historyObj.progress = Int16(item.progress)
                historyObj.total = Int16(item.total)
                historyObj.scrollPosition = item.scrollPosition.map { NSNumber(value: $0) }
                historyObj.completed = item.completed

                if historyObj.chapter == nil {
                    if let existingChapter = CoreDataManager.shared.getChapter(chapterId: cid, context: context) {
                        historyObj.chapter = existingChapter
                    } else if item.chapterTitle != nil || item.chapterNumber != nil || item.volumeNumber != nil {
                        let chapterObj = ChapterObject(context: context)
                        chapterObj.sourceId = item.sourceId
                        chapterObj.mangaId = item.mangaId
                        chapterObj.id = item.chapterId
                        chapterObj.title = item.chapterTitle
                        chapterObj.chapter = item.chapterNumber.map { NSNumber(value: $0) }
                        chapterObj.volume = item.volumeNumber.map { NSNumber(value: $0) }
                        chapterObj.lang = item.chapterLang ?? ""
                        chapterObj.scanlator = item.chapterScanlator
                        chapterObj.url = item.chapterUrl
                        chapterObj.dateUploaded = item.chapterDateUploaded
                        chapterObj.sourceOrder = Int16(item.chapterSourceOrder ?? 0)
                        chapterObj.manga = CoreDataManager.shared.getManga(mangaId: cid.mangaIdentifier, context: context)
                        historyObj.chapter = chapterObj
                    }
                }
            }

            // Trackers
            if !overwriteExisting {
                for (key, _) in payload.trackTombstones where payload.trackItems[key] == nil {
                    let parts = key.components(separatedBy: "::")
                    if parts.count >= 3 {
                        CoreDataManager.shared.removeTrack(
                            trackerId: parts[0],
                            mangaId: .init(sourceKey: parts[1], mangaKey: parts.dropFirst(2).joined(separator: "::")),
                            context: context
                        )
                    }
                }
            }
            for item in payload.trackItems.values {
                let mangaId = MangaIdentifier(sourceKey: item.sourceId, mangaKey: item.mangaId)
                let obj = CoreDataManager.shared.getTrack(trackerId: item.trackerId, mangaId: mangaId, context: context)
                    ?? TrackObject(context: context)
                obj.id = item.id
                obj.trackerId = item.trackerId
                obj.mangaId = item.mangaId
                obj.sourceId = item.sourceId
                obj.title = item.title
                obj.chapterOffset = Int16(item.chapterOffset)
            }

            // Reading sessions
            let existingSessions = Set(
                CoreDataManager.shared.getSessions(context: context)
                    .compactMap { BackupReadingSession($0) }
                    .map { "\($0.sourceId)::\($0.mangaId)::\($0.chapterId)::\(Int64(($0.startDate.timeIntervalSince1970 * 1000).rounded()))" }
            )
            for (key, item) in payload.readingSessions where !existingSessions.contains(key) {
                guard item.endDate > item.startDate && item.pagesRead > 0 else { continue }
                let sessionObj = ReadingSessionObject(context: context)
                sessionObj.pagesRead = Int16(item.pagesRead)
                sessionObj.startDate = item.startDate
                sessionObj.endDate = item.endDate
                let cid = ChapterIdentifier(sourceKey: item.sourceId, mangaKey: item.mangaId, chapterKey: item.chapterId)
                sessionObj.history = CoreDataManager.shared.getHistory(chapterId: cid, context: context)
            }

            // Vocabulary
            for item in payload.vocabulary.values where !CoreDataManager.shared.hasVocab(word: item.word, reading: item.reading, context: context) {
                let obj = VocabObject(context: context)
                obj.sourceId = item.sourceId
                obj.mangaId = item.mangaId
                obj.chapterId = item.chapterId
                obj.word = item.word
                obj.reading = item.reading
                obj.sentence = item.sentence
                obj.clozeOffset = item.clozeOffset.map(Int16.init) ?? 0
                obj.clozeText = item.clozeText
                obj.page = Int16(item.page)
                obj.createdDate = item.createdDate
            }

            // Custom sources
            for (id, item) in payload.customSources {
                CoreDataManager.shared.removeSource(key: id, context: context)
                let obj = SourceObject(context: context)
                obj.id = item.id
                obj.apiVersion = item.apiVersion ?? "0.7"
                obj.customSource = item.config as NSObject
                needsReloadSources = true
            }
            if !overwriteExisting {
                for id in payload.customSourceTombstones.keys where payload.customSources[id] == nil {
                    CoreDataManager.shared.removeSource(key: id, context: context)
                    needsReloadSources = true
                }
            }

            try? context.save()
        }

        if needsReloadSources {
            await SourceManager.shared.reloadSources()
        }

        // 3. Install embedded source packages from local backup if provided
        if let sourcePackages {
            let localSources = Dictionary(
                uniqueKeysWithValues: (await SourcePackageArchiver.installedPackagedSources()).map { ($0.sourceKey, $0) }
            )
            for (key, data) in sourcePackages {
                let remoteSha = payload.installedSources[key]?.sha256
                if let local = localSources[key], let remoteSha, local.sha256 == remoteSha {
                    continue
                }
                await SourcePackageArchiver.installSourcePackage(data: data, expectedKey: key)
            }
        }

        // 4. Settings
        let allSourceKeys = Array(Set(payload.customSources.keys).union(payload.installedSources.keys))
        await MainActor.run {
            SyncPrefsTracker.shared.apply(
                payload.prefs,
                includeSensitive: includeSensitiveSettings,
                sourceKeys: allSourceKeys
            )
        }

        // 5. Update tombstones & library index
        await SyncTombstoneStore.shared.replace(with: payload, nowMs: SyncTombstoneStore.nowMs())
        _ = await LibraryIndexStore.shared.rebuildFromCoreData()

        await MainActor.run {
            NotificationCenter.default.post(name: .updateHistory, object: nil)
            NotificationCenter.default.post(name: .updateTrackers, object: nil)
            NotificationCenter.default.post(name: .updateCategories, object: nil)
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
        }
    }
}
