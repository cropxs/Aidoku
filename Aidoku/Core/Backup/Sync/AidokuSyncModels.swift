//
//  AidokuSyncModels.swift
//  Aidoku
//
//  Unified lightweight sync/backup models, zlib+SHA-256 codec, and lossless bidirectional merge.
//

import CryptoKit
import Foundation

// MARK: - Sync Data Models

struct SyncLibraryItem: Codable, Hashable, Sendable {
    var sourceId: String
    var mangaId: String
    var title: String
    var normalizedTitle: String
    var author: String?
    var artist: String?
    var desc: String?
    var tags: [String]?
    var cover: String?
    var url: String?
    var status: Int
    var nsfw: Int
    var viewer: Int
    var neverUpdate: Bool
    var chapterFlags: Int
    var langFilter: String?
    var scanlatorFilter: [String]?
    var editedKeys: Int

    var dateAdded: Date
    var lastOpened: Date
    var lastRead: Date?
    var lastUpdated: Date
    var lastUpdatedChapters: Date?
    var lastChapter: Date?
    var categories: [String]

    // Quick index reading summary
    var latestChapterId: String?
    var latestChapterTitle: String?
    var latestChapterNumber: Float?
    var latestVolumeNumber: Float?
    var latestReadPage: Int?
    var latestReadTotal: Int?
    var latestReadCompleted: Bool?
    var latestReadDate: Date?

    var updatedAtMs: Int64

    var key: String { "\(sourceId)::\(mangaId)" }
}

struct SyncHistoryItem: Codable, Hashable, Sendable {
    var sourceId: String
    var mangaId: String
    var chapterId: String
    var dateRead: Date
    var progress: Int
    var total: Int
    var scrollPosition: Double?
    var completed: Bool

    // Lightweight chapter stub for offline History / Continue Reading display
    var chapterTitle: String?
    var chapterNumber: Float?
    var volumeNumber: Float?
    var chapterLang: String?
    var chapterScanlator: String?
    var chapterUrl: String?
    var chapterDateUploaded: Date?
    var chapterSourceOrder: Int?

    var updatedAtMs: Int64

    var key: String { "\(sourceId)::\(mangaId)::\(chapterId)" }
}

struct SyncCategoryItem: Codable, Hashable, Sendable {
    var title: String
    var sort: Int
    var group: Bool
    var data: Data?
    var updatedAtMs: Int64
}

struct SyncTrackItem: Codable, Hashable, Sendable {
    var id: String
    var trackerId: String
    var mangaId: String
    var sourceId: String
    var title: String?
    var chapterOffset: Int
    var updatedAtMs: Int64

    var key: String { "\(trackerId)::\(sourceId)::\(mangaId)" }
}

struct SyncReadingSessionItem: Codable, Hashable, Sendable {
    var sourceId: String
    var mangaId: String
    var chapterId: String
    var pagesRead: Int
    var startDate: Date
    var endDate: Date

    var key: String { "\(sourceId)::\(mangaId)::\(chapterId)::\(Int64((startDate.timeIntervalSince1970 * 1000).rounded()))" }
}

struct SyncVocabItem: Codable, Hashable, Sendable {
    var sourceId: String
    var mangaId: String
    var chapterId: String
    var word: String
    var reading: String?
    var sentence: String?
    var clozeOffset: Int?
    var clozeText: String?
    var page: Int
    var createdDate: Date

    var key: String { "\(word)::\(reading ?? "")" }
}

struct SyncCustomSourceItem: Codable, Hashable, Sendable {
    var id: String
    var apiVersion: String?
    var config: Data
    var updatedAtMs: Int64
}

struct SyncInstalledSourceRef: Codable, Hashable, Sendable {
    var id: String
    var apiVersion: String?
    var name: String
    var version: Int?
    var sha256: String
    var gistId: String?
    var gistFileName: String?
    var byteCount: Int?
    var updatedAtMs: Int64
}

struct SyncPrefValue: Codable, Hashable, Sendable {
    enum ValueKind: String, Codable, Hashable, Sendable {
        case bool
        case int
        case double
        case string
        case stringArray
        case dataBase64
    }

    var kind: ValueKind
    var value: String
    var arrayValue: [String]?
    var updatedAtMs: Int64
}

struct AidokuSyncPayload: Codable, Hashable, Sendable {
    var version: Int = 2

    // Bookshelf / Library Index
    var library: [String: SyncLibraryItem] = [:]
    var libraryTombstones: [String: Int64] = [:]

    // Categories & Filter Groups
    var categories: [String: SyncCategoryItem] = [:]
    var categoryTombstones: [String: Int64] = [:]

    // Reading Progress & History
    var history: [String: SyncHistoryItem] = [:]
    var historyTombstones: [String: Int64] = [:]

    // Reading Stats & Trackers & Text-Only Vocabulary
    var readingSessions: [String: SyncReadingSessionItem] = [:]
    var trackItems: [String: SyncTrackItem] = [:]
    var trackTombstones: [String: Int64] = [:]
    var vocabulary: [String: SyncVocabItem] = [:]

    // Sources (lists, built-in custom servers, and packaged local/external .aix refs)
    var sourceLists: [String: Int64] = [:]
    var sourceListTombstones: [String: Int64] = [:]
    var customSources: [String: SyncCustomSourceItem] = [:]
    var customSourceTombstones: [String: Int64] = [:]
    var installedSources: [String: SyncInstalledSourceRef] = [:]
    var installedSourceTombstones: [String: Int64] = [:]

    // App & Source Settings
    var prefs: [String: SyncPrefValue] = [:]
}

struct AidokuSyncEnvelope: Codable, Sendable {
    var schema: Int = 2
    var app: String = "Aidoku"
    var updatedAtMs: Int64
    var contentHash: String
    var compressedBase64: String
}

/// Local lightweight backup file format (stored in Documents/Backups/ as .aib).
struct AidokuLocalBackupEnvelope: Codable, Sendable {
    var formatVersion: Int = 2
    var app: String = "Aidoku"
    var name: String?
    var date: Date
    var automatic: Bool
    var version: String?
    var payload: AidokuSyncPayload
    /// Optional embedded `.aix` source package binaries keyed by `sourceKey` (never covers/caches).
    var sourcePackages: [String: Data]?
}

// MARK: - Codec

enum AidokuSyncCodecError: LocalizedError {
    case invalidEnvelope
    case corruptedChecksum
    case decompressionFailed

    var errorDescription: String? {
        switch self {
            case .invalidEnvelope:
                return "同步数据格式无效"
            case .corruptedChecksum:
                return "同步数据 SHA-256 校验失败，已放弃写入以保护本地数据"
            case .decompressionFailed:
                return "同步数据解压失败"
        }
    }
}

enum AidokuSyncCodec {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func contentHash(of payload: AidokuSyncPayload) throws -> String {
        let raw = try encoder.encode(payload)
        return sha256Hex(raw)
    }

    static func encodeEnvelope(_ payload: AidokuSyncPayload, nowMs: Int64) throws -> (envelopeData: Data, contentHash: String) {
        let raw = try encoder.encode(payload)
        let hash = sha256Hex(raw)
        let compressed = try (raw as NSData).compressed(using: .zlib) as Data
        let envelope = AidokuSyncEnvelope(
            schema: 2,
            app: "Aidoku",
            updatedAtMs: nowMs,
            contentHash: hash,
            compressedBase64: compressed.base64EncodedString()
        )
        return (try encoder.encode(envelope), hash)
    }

    static func decodeEnvelope(_ data: Data) throws -> (payload: AidokuSyncPayload, contentHash: String) {
        let env = try decoder.decode(AidokuSyncEnvelope.self, from: data)
        guard env.schema == 2, let compressed = Data(base64Encoded: env.compressedBase64) else {
            throw AidokuSyncCodecError.invalidEnvelope
        }
        let raw: Data
        do {
            raw = try (compressed as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw AidokuSyncCodecError.decompressionFailed
        }
        let hash = sha256Hex(raw)
        guard hash == env.contentHash else {
            throw AidokuSyncCodecError.corruptedChecksum
        }
        let payload = try decoder.decode(AidokuSyncPayload.self, from: raw)
        return (payload, hash)
    }

    static func encodeLocalBackup(_ backup: AidokuLocalBackupEnvelope) throws -> Data {
        let raw = try encoder.encode(backup)
        return try (raw as NSData).compressed(using: .zlib) as Data
    }

    static func decodeLocalBackup(_ data: Data) -> AidokuLocalBackupEnvelope? {
        if let decompressed = try? (data as NSData).decompressed(using: .zlib) as Data,
           let decoded = try? decoder.decode(AidokuLocalBackupEnvelope.self, from: decompressed) {
            return decoded
        }
        return try? decoder.decode(AidokuLocalBackupEnvelope.self, from: data)
    }
}

// MARK: - Lossless Merge (Union + LWW + Tombstones)

enum AidokuSyncMerge {
    static let tombstoneTTLMs: Int64 = 30 * 24 * 3600 * 1000

    static func merge(local: AidokuSyncPayload, remote: AidokuSyncPayload, nowMs: Int64) -> AidokuSyncPayload {
        let cutoff = nowMs - tombstoneTTLMs
        var out = AidokuSyncPayload(version: max(local.version, remote.version))

        mergeLibrary(local: local, remote: remote, cutoff: cutoff, into: &out)
        mergeCategories(local: local, remote: remote, cutoff: cutoff, into: &out)
        mergeHistory(local: local, remote: remote, cutoff: cutoff, into: &out)
        mergeTracks(local: local, remote: remote, cutoff: cutoff, into: &out)
        mergeSources(local: local, remote: remote, cutoff: cutoff, into: &out)

        // Reading sessions & vocabulary: pure union (small and additive)
        out.readingSessions = local.readingSessions.merging(remote.readingSessions) { lhs, rhs in
            lhs.pagesRead >= rhs.pagesRead ? lhs : rhs
        }
        out.vocabulary = local.vocabulary.merging(remote.vocabulary) { lhs, rhs in
            lhs.createdDate >= rhs.createdDate ? lhs : rhs
        }

        // Settings: per-key LWW
        for key in Set(local.prefs.keys).union(remote.prefs.keys) {
            if let chosen = pickNewer(local.prefs[key], remote.prefs[key], by: \.updatedAtMs) {
                out.prefs[key] = chosen
            }
        }

        return out
    }

    private static func mergeLibrary(
        local: AidokuSyncPayload,
        remote: AidokuSyncPayload,
        cutoff: Int64,
        into out: inout AidokuSyncPayload
    ) {
        let keys = Set(local.library.keys)
            .union(remote.library.keys)
            .union(local.libraryTombstones.keys)
            .union(remote.libraryTombstones.keys)
        for key in keys {
            let del = maxOpt(local.libraryTombstones[key], remote.libraryTombstones[key])
            let item = mergeLibraryItem(local.library[key], remote.library[key])
            if let item, del == nil || item.updatedAtMs > del! {
                out.library[key] = item
            } else if let del, del >= cutoff {
                out.libraryTombstones[key] = del
            }
        }
    }

    private static func mergeLibraryItem(_ a: SyncLibraryItem?, _ b: SyncLibraryItem?) -> SyncLibraryItem? {
        guard let a else { return b }
        guard let b else { return a }
        var win = b.updatedAtMs > a.updatedAtMs ? b : a
        win.dateAdded = min(a.dateAdded, b.dateAdded)
        win.lastOpened = max(a.lastOpened, b.lastOpened)
        win.lastUpdated = max(a.lastUpdated, b.lastUpdated)
        win.lastRead = maxDate(a.lastRead, b.lastRead)
        win.lastChapter = maxDate(a.lastChapter, b.lastChapter)
        win.lastUpdatedChapters = maxDate(a.lastUpdatedChapters, b.lastUpdatedChapters)
        if win.cover == nil { win.cover = a.cover ?? b.cover }
        if win.author == nil { win.author = a.author ?? b.author }
        if win.desc == nil { win.desc = a.desc ?? b.desc }
        if (b.latestReadDate ?? .distantPast) > (a.latestReadDate ?? .distantPast) {
            win.latestChapterId = b.latestChapterId
            win.latestChapterTitle = b.latestChapterTitle
            win.latestChapterNumber = b.latestChapterNumber
            win.latestVolumeNumber = b.latestVolumeNumber
            win.latestReadPage = b.latestReadPage
            win.latestReadTotal = b.latestReadTotal
            win.latestReadCompleted = b.latestReadCompleted
            win.latestReadDate = b.latestReadDate
        }
        return win
    }

    private static func mergeCategories(
        local: AidokuSyncPayload,
        remote: AidokuSyncPayload,
        cutoff: Int64,
        into out: inout AidokuSyncPayload
    ) {
        let keys = Set(local.categories.keys)
            .union(remote.categories.keys)
            .union(local.categoryTombstones.keys)
            .union(remote.categoryTombstones.keys)
        for key in keys {
            let del = maxOpt(local.categoryTombstones[key], remote.categoryTombstones[key])
            let item = pickNewer(local.categories[key], remote.categories[key], by: \.updatedAtMs)
            if let item, del == nil || item.updatedAtMs > del! {
                out.categories[key] = item
            } else if let del, del >= cutoff {
                out.categoryTombstones[key] = del
            }
        }
    }

    private static func mergeHistory(
        local: AidokuSyncPayload,
        remote: AidokuSyncPayload,
        cutoff: Int64,
        into out: inout AidokuSyncPayload
    ) {
        let keys = Set(local.history.keys)
            .union(remote.history.keys)
            .union(local.historyTombstones.keys)
            .union(remote.historyTombstones.keys)
        for key in keys {
            let del = maxOpt(local.historyTombstones[key], remote.historyTombstones[key])
            let item = mergeHistoryItem(local.history[key], remote.history[key])
            if let item, del == nil || item.updatedAtMs > del! {
                out.history[key] = item
            } else if let del, del >= cutoff {
                out.historyTombstones[key] = del
            }
        }
    }

    private static func mergeHistoryItem(_ a: SyncHistoryItem?, _ b: SyncHistoryItem?) -> SyncHistoryItem? {
        guard let a else { return b }
        guard let b else { return a }
        if abs(a.updatedAtMs - b.updatedAtMs) < 60_000 {
            if a.completed != b.completed {
                var win = a.completed ? a : b
                win.updatedAtMs = max(a.updatedAtMs, b.updatedAtMs)
                return win
            }
            if b.progress > a.progress {
                var win = b
                win.updatedAtMs = max(a.updatedAtMs, b.updatedAtMs)
                return win
            }
            var win = a
            win.updatedAtMs = max(a.updatedAtMs, b.updatedAtMs)
            return win
        }
        return b.updatedAtMs > a.updatedAtMs ? b : a
    }

    private static func mergeTracks(
        local: AidokuSyncPayload,
        remote: AidokuSyncPayload,
        cutoff: Int64,
        into out: inout AidokuSyncPayload
    ) {
        let keys = Set(local.trackItems.keys)
            .union(remote.trackItems.keys)
            .union(local.trackTombstones.keys)
            .union(remote.trackTombstones.keys)
        for key in keys {
            let del = maxOpt(local.trackTombstones[key], remote.trackTombstones[key])
            let item = pickNewer(local.trackItems[key], remote.trackItems[key], by: \.updatedAtMs)
            if let item, del == nil || item.updatedAtMs > del! {
                out.trackItems[key] = item
            } else if let del, del >= cutoff {
                out.trackTombstones[key] = del
            }
        }
    }

    private static func mergeSources(
        local: AidokuSyncPayload,
        remote: AidokuSyncPayload,
        cutoff: Int64,
        into out: inout AidokuSyncPayload
    ) {
        let listKeys = Set(local.sourceLists.keys)
            .union(remote.sourceLists.keys)
            .union(local.sourceListTombstones.keys)
            .union(remote.sourceListTombstones.keys)
        for key in listKeys {
            let del = maxOpt(local.sourceListTombstones[key], remote.sourceListTombstones[key])
            let ts = maxOpt(local.sourceLists[key], remote.sourceLists[key])
            if let ts, del == nil || ts > del! {
                out.sourceLists[key] = ts
            } else if let del, del >= cutoff {
                out.sourceListTombstones[key] = del
            }
        }

        let customKeys = Set(local.customSources.keys)
            .union(remote.customSources.keys)
            .union(local.customSourceTombstones.keys)
            .union(remote.customSourceTombstones.keys)
        for key in customKeys {
            let del = maxOpt(local.customSourceTombstones[key], remote.customSourceTombstones[key])
            let item = pickNewer(local.customSources[key], remote.customSources[key], by: \.updatedAtMs)
            if let item, del == nil || item.updatedAtMs > del! {
                out.customSources[key] = item
            } else if let del, del >= cutoff {
                out.customSourceTombstones[key] = del
            }
        }

        let pkgKeys = Set(local.installedSources.keys)
            .union(remote.installedSources.keys)
            .union(local.installedSourceTombstones.keys)
            .union(remote.installedSourceTombstones.keys)
        for key in pkgKeys {
            let del = maxOpt(local.installedSourceTombstones[key], remote.installedSourceTombstones[key])
            let item = mergeSourceRef(local.installedSources[key], remote.installedSources[key])
            if let item, del == nil || item.updatedAtMs > del! {
                out.installedSources[key] = item
            } else if let del, del >= cutoff {
                out.installedSourceTombstones[key] = del
            }
        }
    }

    private static func mergeSourceRef(_ a: SyncInstalledSourceRef?, _ b: SyncInstalledSourceRef?) -> SyncInstalledSourceRef? {
        guard let a else { return b }
        guard let b else { return a }
        var win: SyncInstalledSourceRef
        if let va = a.version, let vb = b.version, va != vb {
            win = vb > va ? b : a
        } else {
            win = b.updatedAtMs > a.updatedAtMs ? b : a
        }
        // Preserve GitHub Gist pointer if hashes match and one side already uploaded it
        if win.sha256 == a.sha256 && win.gistId == nil {
            win.gistId = a.gistId
            win.gistFileName = a.gistFileName
            win.byteCount = a.byteCount
        }
        if win.sha256 == b.sha256 && win.gistId == nil {
            win.gistId = b.gistId
            win.gistFileName = b.gistFileName
            win.byteCount = b.byteCount
        }
        return win
    }

    private static func maxOpt(_ a: Int64?, _ b: Int64?) -> Int64? {
        switch (a, b) {
            case (let x?, let y?): return max(x, y)
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (nil, nil): return nil
        }
    }

    private static func maxDate(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
            case (let x?, let y?): return max(x, y)
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (nil, nil): return nil
        }
    }

    private static func pickNewer<T>(_ a: T?, _ b: T?, by keyPath: KeyPath<T, Int64>) -> T? {
        switch (a, b) {
            case (let x?, let y?): return y[keyPath: keyPath] > x[keyPath: keyPath] ? y : x
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (nil, nil): return nil
        }
    }
}
