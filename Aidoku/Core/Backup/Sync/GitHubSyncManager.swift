//
//  GitHubSyncManager.swift
//  Aidoku
//
//  Private GitHub Gist bidirectional sync for library index, reading progress,
//  settings, source lists, and deduplicated local source packages.
//

import Foundation
import Security
import SwiftUI

// MARK: - Keychain Token Store

private enum AidokuSyncKeychain {
    private static let service = "com.aidoku.github-sync"
    private static let account = "github-pat"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: AnyObject?
        guard
            SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
            let data = ref as? Data,
            let token = String(data: data, encoding: .utf8),
            !token.isEmpty
        else {
            return nil
        }
        return token
    }

    static func write(_ token: String) {
        let data = Data(token.utf8)
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if SecItemCopyMatching(match as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            var add = match
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func delete() {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(match as CFDictionary)
    }
}

// MARK: - Errors

enum GitHubSyncError: LocalizedError {
    case missingToken
    case unauthorized
    case http(Int)
    case corruptedSourcePackage

    var errorDescription: String? {
        switch self {
            case .missingToken:
                return "请先配置 GitHub Personal Token"
            case .unauthorized:
                return "GitHub Token 无效或缺少 gist 权限"
            case .http(let code):
                return "GitHub 同步请求失败（HTTP \(code)）"
            case .corruptedSourcePackage:
                return "云端漫画源包校验失败，已跳过安装"
        }
    }
}

// MARK: - GitHub Gist Sync Manager

@MainActor
final class GitHubSyncManager: ObservableObject {
    static let shared = GitHubSyncManager()

    static let syncGistDescription = "Aidoku Cloud Sync (AIDOKU-SYNC-V2)"
    static let syncGistFileName = "aidoku-sync-v2.json"
    static let sourceGistDescriptionPrefix = "Aidoku Source Package"

    private let defaults = UserDefaults.standard
    private let enabledKey = "Aidoku.githubSync.enabled"
    private let includeSensitiveKey = "Aidoku.githubSync.includeSensitive"
    private let usernameKey = "Aidoku.githubSync.username"
    private let gistIdKey = "Aidoku.githubSync.gistId"
    private let etagKey = "Aidoku.githubSync.etag"
    private let contentHashKey = "Aidoku.githubSync.contentHash"
    private let lastSyncAtKey = "Aidoku.githubSync.lastSyncAt"
    private let lastSyncBytesKey = "Aidoku.githubSync.lastSyncBytes"
    private let sourceRefsKey = "Aidoku.githubSync.sourceRefs"

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: enabledKey)
            if enabled && hasToken && oldValue != enabled {
                Task { await syncNow() }
            }
        }
    }

    @Published var includeSensitiveSettings: Bool {
        didSet {
            defaults.set(includeSensitiveSettings, forKey: includeSensitiveKey)
            if enabled && hasToken && oldValue != includeSensitiveSettings {
                scheduleSync()
            }
        }
    }

    @Published private(set) var hasToken: Bool
    var currentToken: String? { AidokuSyncKeychain.read() }
    @Published private(set) var username: String
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSyncAt: Date?
    @Published private(set) var lastSyncBytes: Int
    @Published private(set) var lastSummary: String = ""
    @Published private(set) var lastError: String?
    @Published private(set) var backedUpSourcesCount: Int = 0
    @Published private(set) var hasPreSyncSnapshot: Bool = false
    @Published private(set) var lastReport: SyncRunReport?

    struct SyncRunReport: Equatable, Sendable {
        let date: Date
        let outcome: String
        let libraryCount: Int
        let historyCount: Int
        let categoriesCount: Int
        let sourcesCount: Int
        let settingsCount: Int
        let sourcesUploaded: Int
        let sourcesInstalled: Int
        let payloadBytes: Int
    }

    private var gistId: String?
    private var lastETag: String?
    private var lastContentHash: String?
    private var cachedSourceRefs: [String: SyncInstalledSourceRef] = [:]
    private var lastSyncedPayload: AidokuSyncPayload?
    private var lastOpenAttemptAt: Date = .distantPast
    private var debounceTask: Task<Void, Never>?

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private struct SourcePackageEnvelope: Codable {
        let key: String
        let version: Int?
        let sha256: String
        let zipBase64: String
    }

    private struct GistSummary: Decodable {
        struct GistFile: Decodable {
            let filename: String?
            let content: String?
            let truncated: Bool?
            let raw_url: String?
            let size: Int?
        }

        let id: String
        let description: String?
        let created_at: String?
        let files: [String: GistFile]
    }

    private enum PullResult {
        case notModified
        case loaded(Data, etag: String?)
        case missingFile
        case notFound
    }

    private init() {
        enabled = defaults.bool(forKey: enabledKey)
        includeSensitiveSettings = defaults.bool(forKey: includeSensitiveKey)
        hasToken = AidokuSyncKeychain.read() != nil
        username = defaults.string(forKey: usernameKey) ?? ""
        gistId = defaults.string(forKey: gistIdKey)
        lastETag = defaults.string(forKey: etagKey)
        lastContentHash = defaults.string(forKey: contentHashKey)
        let ts = defaults.double(forKey: lastSyncAtKey)
        lastSyncAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        lastSyncBytes = defaults.integer(forKey: lastSyncBytesKey)
        hasPreSyncSnapshot = AidokuSyncDataBridge.hasPreSyncSnapshot

        if let data = defaults.data(forKey: sourceRefsKey),
           let decoded = try? JSONDecoder().decode([String: SyncInstalledSourceRef].self, from: data) {
            cachedSourceRefs = decoded
            backedUpSourcesCount = decoded.values.filter { $0.gistId != nil }.count
        }

        SyncPrefsTracker.shared.onPrefChanged = { [weak self] in
            self?.scheduleSync()
        }
    }

    func syncOnAppOpen() {
        guard enabled, hasToken, !isSyncing else { return }
        if Date().timeIntervalSince(lastOpenAttemptAt) < 5 { return }
        lastOpenAttemptAt = Date()
        Task { await performSync(forceFullCheck: false) }
    }

    func syncOnBackupsEnter() {
        guard enabled, hasToken, !isSyncing else { return }
        if Date().timeIntervalSince(lastOpenAttemptAt) < 1.5 { return }
        lastOpenAttemptAt = Date()
        Task { await performSync(forceFullCheck: false) }
    }

    func scheduleSync(delaySeconds: Double = 2) {
        guard enabled, hasToken else { return }
        debounceTask?.cancel()
        let nanos = UInt64(max(delaySeconds, 0.2) * 1_000_000_000)
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled else { return }
            await self.performSync(forceFullCheck: false)
        }
    }

    func syncNow() async {
        debounceTask?.cancel()
        debounceTask = nil
        await performSync(forceFullCheck: true)
    }

    func connect(token raw: String) async throws -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GitHubSyncError.missingToken }
        let user = try await fetchUser(token: token)
        AidokuSyncKeychain.write(token)
        hasToken = true
        username = user
        defaults.set(user, forKey: usernameKey)

        gistId = nil
        lastETag = nil
        lastContentHash = nil
        lastSyncedPayload = nil
        defaults.removeObject(forKey: gistIdKey)
        defaults.removeObject(forKey: etagKey)
        defaults.removeObject(forKey: contentHashKey)
        lastError = nil

        if !enabled {
            enabled = true
        } else {
            await performSync(forceFullCheck: true)
        }
        return user
    }

    func disconnect() {
        debounceTask?.cancel()
        debounceTask = nil
        AidokuSyncKeychain.delete()
        hasToken = false
        username = ""
        gistId = nil
        lastETag = nil
        lastContentHash = nil
        lastSyncedPayload = nil
        cachedSourceRefs = [:]
        backedUpSourcesCount = 0
        lastSummary = ""
        lastError = nil
        enabled = false
        for key in [usernameKey, gistIdKey, etagKey, contentHashKey, sourceRefsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    func restorePreSyncSnapshot() async -> Bool {
        let ok = await AidokuSyncDataBridge.restorePreSyncSnapshot()
        if ok {
            lastSummary = "已恢复同步前本地快照"
        }
        return ok
    }

    // MARK: - Core Sync Pipeline

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private func performSync(forceFullCheck: Bool) async {
        guard !isSyncing, enabled, let token = AidokuSyncKeychain.read(), !token.isEmpty else { return }
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        do {
            for attempt in 0..<3 {
                let now = SyncTombstoneStore.nowMs()
                let localPayload = await AidokuSyncDataBridge.exportPayload(
                    nowMs: now,
                    includeSensitiveSettings: includeSensitiveSettings,
                    cachedSourceRefs: cachedSourceRefs,
                    previousPayload: lastSyncedPayload
                )
                let localHash = try AidokuSyncCodec.contentHash(of: localPayload)

                if gistId == nil {
                    try await resolveOrMergeDuplicateGists(token: token, nowMs: now)
                }

                var remotePayload: AidokuSyncPayload?
                var remoteHash: String?
                var remoteBytes = 0
                var fetchedETag: String?

                if let gid = gistId {
                    let pull = try await pullSyncGist(id: gid, token: token, etag: forceFullCheck ? nil : lastETag)
                    switch pull {
                        case .notModified:
                            let hasMissingSourceUploads = localPayload.installedSources.values.contains { $0.gistId == nil }
                            if localHash == lastContentHash && !hasMissingSourceUploads {
                                lastSyncAt = Date()
                                defaults.set(lastSyncAt!.timeIntervalSince1970, forKey: lastSyncAtKey)
                                lastSummary = "云端已是最新，无需上传"
                                return
                            }
                            let fresh = try await pullSyncGist(id: gid, token: token, etag: nil)
                            if case .loaded(let envData, let etag) = fresh {
                                let decoded = try AidokuSyncCodec.decodeEnvelope(envData)
                                remotePayload = decoded.payload
                                remoteHash = decoded.contentHash
                                remoteBytes = envData.count
                                fetchedETag = etag
                            }

                        case .loaded(let envData, let etag):
                            let decoded = try AidokuSyncCodec.decodeEnvelope(envData)
                            remotePayload = decoded.payload
                            remoteHash = decoded.contentHash
                            remoteBytes = envData.count
                            fetchedETag = etag

                        case .missingFile:
                            remotePayload = nil
                            remoteHash = nil

                        case .notFound:
                            gistId = nil
                            lastETag = nil
                            defaults.removeObject(forKey: gistIdKey)
                            defaults.removeObject(forKey: etagKey)
                            continue
                    }
                }

                var merged: AidokuSyncPayload = remotePayload.map {
                    AidokuSyncMerge.merge(local: localPayload, remote: $0, nowMs: now)
                } ?? localPayload

                // Sync packaged (.aix) local sources with GitHub deduplication
                let sourceStats = try await syncSourcePackages(merged: &merged, localPayload: localPayload, token: token)
                let mergedHash = try AidokuSyncCodec.contentHash(of: merged)

                if mergedHash != localHash || sourceStats.installedFromRemote > 0 {
                    await AidokuSyncDataBridge.savePreSyncSnapshot(includeSensitiveSettings: includeSensitiveSettings)
                    hasPreSyncSnapshot = AidokuSyncDataBridge.hasPreSyncSnapshot
                    await AidokuSyncDataBridge.applyPayload(
                        merged,
                        overwriteExisting: false,
                        includeSensitiveSettings: includeSensitiveSettings
                    )
                }

                if remoteHash == nil || mergedHash != remoteHash {
                    let (envData, hash) = try AidokuSyncCodec.encodeEnvelope(merged, nowMs: now)
                    guard let envString = String(data: envData, encoding: .utf8) else {
                        throw AidokuSyncCodecError.invalidEnvelope
                    }

                    if let gid = gistId {
                        if let expected = fetchedETag,
                           try await gistChangedExternally(id: gid, token: token, expectedETag: expected),
                           attempt < 2 {
                            continue
                        }
                        let newETag = try await updateSyncGist(id: gid, content: envString, token: token)
                        lastETag = newETag ?? fetchedETag
                    } else {
                        let (newId, newETag) = try await createSyncGist(content: envString, token: token)
                        gistId = newId
                        defaults.set(newId, forKey: gistIdKey)
                        lastETag = newETag
                    }

                    lastContentHash = hash
                    lastSyncBytes = envData.count
                    var parts = ["已同步上传（\(formatBytes(envData.count))）"]
                    if sourceStats.uploaded > 0 {
                        parts.append("新增源备份 \(sourceStats.uploaded) 个")
                    }
                    if sourceStats.installedFromRemote > 0 {
                        parts.append("安装源 \(sourceStats.installedFromRemote) 个")
                    }
                    lastSummary = parts.joined(separator: " · ")
                } else {
                    lastETag = fetchedETag ?? lastETag
                    lastContentHash = mergedHash
                    if remoteBytes > 0 { lastSyncBytes = remoteBytes }
                    if sourceStats.installedFromRemote > 0 {
                        lastSummary = "已从云端合并并安装 \(sourceStats.installedFromRemote) 个漫画源"
                    } else if mergedHash != localHash {
                        lastSummary = "已从云端合并更新（\(formatBytes(lastSyncBytes))）"
                    } else {
                        lastSummary = "云端已是最新（\(formatBytes(lastSyncBytes))）"
                    }
                }

                lastSyncedPayload = merged
                cachedSourceRefs = merged.installedSources
                backedUpSourcesCount = cachedSourceRefs.values.filter { $0.gistId != nil }.count
                if let refsData = try? JSONEncoder().encode(cachedSourceRefs) {
                    defaults.set(refsData, forKey: sourceRefsKey)
                }

                lastSyncAt = Date()
                if let lastETag { defaults.set(lastETag, forKey: etagKey) }
                if let lastContentHash { defaults.set(lastContentHash, forKey: contentHashKey) }
                defaults.set(lastSyncAt!.timeIntervalSince1970, forKey: lastSyncAtKey)
                defaults.set(lastSyncBytes, forKey: lastSyncBytesKey)
                lastReport = SyncRunReport(
                    date: lastSyncAt!,
                    outcome: lastSummary,
                    libraryCount: merged.library.count,
                    historyCount: merged.history.count,
                    categoriesCount: merged.categories.count,
                    sourcesCount: merged.customSources.count + merged.installedSources.count,
                    settingsCount: merged.prefs.count,
                    sourcesUploaded: sourceStats.uploaded,
                    sourcesInstalled: sourceStats.installedFromRemote,
                    payloadBytes: lastSyncBytes
                )
                return
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Local Source Package Sync & Deduplication

    private func syncSourcePackages(
        merged: inout AidokuSyncPayload,
        localPayload: AidokuSyncPayload,
        token: String
    ) async throws -> (uploaded: Int, installedFromRemote: Int) {
        var uploadedCount = 0
        var installedCount = 0

        let localPackaged = await SourcePackageArchiver.installedPackagedSources()
        let localByKey = Dictionary(uniqueKeysWithValues: localPackaged.map { ($0.sourceKey, $0) })

        // 1. Upload local source packages ONLY if GitHub does not already have an identical backup (by sourceKey + sha256)
        let keysNeedingGist = merged.installedSources.compactMap { key, ref -> String? in
            guard localByKey[key] != nil else { return nil }
            return ref.gistId == nil ? key : nil
        }

        var existingRemoteSourceGists: [String: (gistId: String, fileName: String, size: Int?)] = [:]
        if !keysNeedingGist.isEmpty {
            let allGists = try await listGists(token: token)
            for gist in allGists {
                guard let desc = gist.description, desc.hasPrefix(Self.sourceGistDescriptionPrefix) else { continue }
                if let file = gist.files.values.first, let fileName = file.filename {
                    existingRemoteSourceGists[desc] = (gist.id, fileName, file.size)
                }
            }
        }

        for key in keysNeedingGist {
            guard var ref = merged.installedSources[key], let pkg = localByKey[key] else { continue }
            let desc = sourceGistDescription(sourceKey: key, sha256: pkg.sha256)

            // Deduplication hit on GitHub: reuse existing Gist without re-uploading!
            if let existing = existingRemoteSourceGists[desc] {
                ref.gistId = existing.gistId
                ref.gistFileName = existing.fileName
                ref.byteCount = existing.size
                ref.sha256 = pkg.sha256
                merged.installedSources[key] = ref
                continue
            }

            // Archive .aix package and upload once
            guard let aixData = SourcePackageArchiver.archiveSourcePackage(at: pkg.directoryURL),
                  aixData.count <= SourcePackageArchiver.maxUploadBytes else {
                continue
            }
            let envelope = SourcePackageEnvelope(
                key: key,
                version: pkg.version,
                sha256: pkg.sha256,
                zipBase64: aixData.base64EncodedString()
            )
            let jsonData = try JSONEncoder().encode(envelope)
            guard let jsonText = String(data: jsonData, encoding: .utf8) else { continue }
            let fileName = safeSourceFileName(sourceKey: key, sha256: pkg.sha256)
            let createdId = try await createPrivateGist(description: desc, fileName: fileName, content: jsonText, token: token)
            ref.gistId = createdId
            ref.gistFileName = fileName
            ref.byteCount = aixData.count
            ref.sha256 = pkg.sha256
            merged.installedSources[key] = ref
            uploadedCount += 1
        }

        // 2. Remove sources that were deleted on the other device
        for (key, _) in merged.installedSourceTombstones where merged.installedSources[key] == nil && localByKey[key] != nil {
            await SourceManager.shared.remove(sourceKey: key)
        }

        // 3. Download & install sources present on GitHub/other device but missing (or older) locally
        for (key, ref) in merged.installedSources {
            if let local = localByKey[key] {
                if local.sha256 == ref.sha256 { continue }
                if let lv = local.version, let rv = ref.version, lv >= rv { continue }
                if let localRef = localPayload.installedSources[key], localRef.updatedAtMs >= ref.updatedAtMs { continue }
            }
            guard let gistId = ref.gistId else { continue }
            if let pkgData = try await pullSourceGist(id: gistId, fileName: ref.gistFileName, expectedSha256: ref.sha256, token: token) {
                if await SourcePackageArchiver.installSourcePackage(data: pkgData, expectedKey: key) {
                    installedCount += 1
                }
            }
        }

        return (uploadedCount, installedCount)
    }

    private func sourceGistDescription(sourceKey: String, sha256: String) -> String {
        "\(Self.sourceGistDescriptionPrefix) [\(sourceKey)] [\(sha256.prefix(12))]"
    }

    private func safeSourceFileName(sourceKey: String, sha256: String) -> String {
        let safeKey = sourceKey.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return "aidoku-source-\(String(safeKey))-\(sha256.prefix(12)).json"
    }

    // MARK: - GitHub REST API

    private func request(_ method: String, url: URL, token: String, etag: String? = nil, body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag, !etag.isEmpty {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func fetchUser(token: String) async throws -> String {
        let req = request("GET", url: URL(string: "https://api.github.com/user")!, token: token)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }
        struct UserResp: Decodable { let login: String }
        return try JSONDecoder().decode(UserResp.self, from: data).login
    }

    private func listGists(token: String) async throws -> [GistSummary] {
        let url = URL(string: "https://api.github.com/gists?per_page=100")!
        let (data, resp) = try await session.data(for: request("GET", url: url, token: token))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }
        return try JSONDecoder().decode([GistSummary].self, from: data)
    }

    private func resolveOrMergeDuplicateGists(token: String, nowMs: Int64) async throws {
        let list = try await listGists(token: token)
        let matches = list.filter {
            $0.description == Self.syncGistDescription || $0.files[Self.syncGistFileName] != nil
        }.sorted { ($0.created_at ?? "") < ($1.created_at ?? "") }

        guard let primary = matches.first else { return }
        gistId = primary.id
        defaults.set(primary.id, forKey: gistIdKey)

        if matches.count > 1 {
            var mergedAll: AidokuSyncPayload?
            for extra in matches.dropFirst() {
                if case .loaded(let envData, _) = try await pullSyncGist(id: extra.id, token: token, etag: nil),
                   let decoded = try? AidokuSyncCodec.decodeEnvelope(envData) {
                    mergedAll = mergedAll.map { AidokuSyncMerge.merge(local: $0, remote: decoded.payload, nowMs: nowMs) } ?? decoded.payload
                }
                _ = try? await session.data(for: request("DELETE", url: URL(string: "https://api.github.com/gists/\(extra.id)")!, token: token))
            }
            if let mergedAll {
                await AidokuSyncDataBridge.savePreSyncSnapshot(includeSensitiveSettings: includeSensitiveSettings)
                hasPreSyncSnapshot = AidokuSyncDataBridge.hasPreSyncSnapshot
                let local = await AidokuSyncDataBridge.exportPayload(
                    nowMs: nowMs,
                    includeSensitiveSettings: includeSensitiveSettings,
                    cachedSourceRefs: cachedSourceRefs
                )
                let combined = AidokuSyncMerge.merge(local: local, remote: mergedAll, nowMs: nowMs)
                await AidokuSyncDataBridge.applyPayload(
                    combined,
                    overwriteExisting: false,
                    includeSensitiveSettings: includeSensitiveSettings
                )
            }
        }
    }

    private func pullSyncGist(id: String, token: String, etag: String?) async throws -> PullResult {
        let url = URL(string: "https://api.github.com/gists/\(id)")!
        let (data, resp) = try await session.data(for: request("GET", url: url, token: token, etag: etag))
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        let newETag = http?.value(forHTTPHeaderField: "ETag")
        if code == 304 { return .notModified }
        if code == 404 { return .notFound }
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }

        let detail = try JSONDecoder().decode(GistSummary.self, from: data)
        guard let file = detail.files[Self.syncGistFileName] else { return .missingFile }
        if file.truncated == true, let rawStr = file.raw_url, let rawURL = URL(string: rawStr) {
            let (rawData, rawResp) = try await session.data(for: request("GET", url: rawURL, token: token))
            let rawCode = (rawResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(rawCode) else { throw GitHubSyncError.http(rawCode) }
            return .loaded(rawData, etag: newETag)
        }
        guard let text = file.content, let contentData = text.data(using: .utf8), !contentData.isEmpty else {
            return .missingFile
        }
        return .loaded(contentData, etag: newETag)
    }

    private func pullSourceGist(id: String, fileName: String?, expectedSha256: String, token: String) async throws -> Data? {
        let url = URL(string: "https://api.github.com/gists/\(id)")!
        let (data, resp) = try await session.data(for: request("GET", url: url, token: token))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }

        let detail = try JSONDecoder().decode(GistSummary.self, from: data)
        let file = fileName.flatMap { detail.files[$0] } ?? detail.files.values.first
        guard let file else { return nil }

        let jsonData: Data
        if file.truncated == true, let rawStr = file.raw_url, let rawURL = URL(string: rawStr) {
            let (rawData, rawResp) = try await session.data(for: request("GET", url: rawURL, token: token))
            let rawCode = (rawResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(rawCode) else { throw GitHubSyncError.http(rawCode) }
            jsonData = rawData
        } else if let text = file.content, let contentData = text.data(using: .utf8) {
            jsonData = contentData
        } else {
            return nil
        }

        let envelope = try JSONDecoder().decode(SourcePackageEnvelope.self, from: jsonData)
        guard envelope.sha256 == expectedSha256, let zipData = Data(base64Encoded: envelope.zipBase64) else {
            throw GitHubSyncError.corruptedSourcePackage
        }
        return zipData
    }

    private func gistChangedExternally(id: String, token: String, expectedETag: String) async throws -> Bool {
        let url = URL(string: "https://api.github.com/gists/\(id)")!
        let (_, resp) = try await session.data(for: request("GET", url: url, token: token, etag: expectedETag))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return code == 200
    }

    private func createSyncGist(content: String, token: String) async throws -> (id: String, etag: String?) {
        let bodyObj: [String: Any] = [
            "description": Self.syncGistDescription,
            "public": false,
            "files": [Self.syncGistFileName: ["content": content]]
        ]
        let body = try JSONSerialization.data(withJSONObject: bodyObj)
        let (data, resp) = try await session.data(for: request("POST", url: URL(string: "https://api.github.com/gists")!, token: token, body: body))
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }
        struct CreateResp: Decodable { let id: String }
        let created = try JSONDecoder().decode(CreateResp.self, from: data)
        return (created.id, http?.value(forHTTPHeaderField: "ETag"))
    }

    private func updateSyncGist(id: String, content: String, token: String) async throws -> String? {
        let bodyObj: [String: Any] = [
            "description": Self.syncGistDescription,
            "files": [Self.syncGistFileName: ["content": content]]
        ]
        let body = try JSONSerialization.data(withJSONObject: bodyObj)
        let url = URL(string: "https://api.github.com/gists/\(id)")!
        let (_, resp) = try await session.data(for: request("PATCH", url: url, token: token, body: body))
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }
        return http?.value(forHTTPHeaderField: "ETag")
    }

    private func createPrivateGist(description: String, fileName: String, content: String, token: String) async throws -> String {
        let bodyObj: [String: Any] = [
            "description": description,
            "public": false,
            "files": [fileName: ["content": content]]
        ]
        let body = try JSONSerialization.data(withJSONObject: bodyObj)
        let (data, resp) = try await session.data(for: request("POST", url: URL(string: "https://api.github.com/gists")!, token: token, body: body))
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 401 || code == 403 { throw GitHubSyncError.unauthorized }
        guard (200..<300).contains(code) else { throw GitHubSyncError.http(code) }
        struct CreateResp: Decodable { let id: String }
        return try JSONDecoder().decode(CreateResp.self, from: data).id
    }

    private func formatBytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
