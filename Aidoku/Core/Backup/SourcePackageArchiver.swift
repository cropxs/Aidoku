//
//  SourcePackageArchiver.swift
//  Aidoku
//
//  Enumerates, hashes, packages, and restores locally installed (.aix) source bundles.
//

import AidokuRunner
import CryptoKit
import Foundation
import ZIPFoundation

struct InstalledSourcePackageInfo: Sendable {
    let sourceKey: String
    let apiVersion: String?
    let name: String
    let version: Int?
    let directoryURL: URL
    let sha256: String
}

enum SourcePackageArchiver {
    /// Maximum single packaged `.aix` size allowed for GitHub Gist upload (20 MB raw zip).
    static let maxUploadBytes = 20 * 1024 * 1024

    static func installedPackagedSources() async -> [InstalledSourcePackageInfo] {
        let objects: [SourceObjectData] = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getSources(context: context).map { $0.toData() }
        }

        var results: [InstalledSourcePackageInfo] = []
        for obj in objects {
            // Skip custom built-in sources (local, demo, komga, kavita, suwayomi); they are backed up via config.
            guard obj.customSource == nil, let relativePath = obj.path, !relativePath.isEmpty else {
                continue
            }
            let dirURL = FileManager.default.applicationSupportDirectory.appendingPathComponent(relativePath)
            guard dirURL.exists else { continue }
            guard let sha256 = computeDirectoryHash(at: dirURL) else { continue }

            let info = obj.toInfo()
            results.append(
                InstalledSourcePackageInfo(
                    sourceKey: obj.id,
                    apiVersion: obj.apiVersion,
                    name: info?.name ?? obj.id,
                    version: info?.version,
                    directoryURL: dirURL,
                    sha256: sha256
                )
            )
        }
        return results.sorted { $0.sourceKey < $1.sourceKey }
    }

    static func computeDirectoryHash(at directoryURL: URL) -> String? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var files: [(relativePath: String, url: URL)] = []
        let basePath = directoryURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let fullPath = fileURL.standardizedFileURL.path
            let relPath = fullPath.hasPrefix(basePath)
                ? String(fullPath.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : fileURL.lastPathComponent
            files.append((relPath, fileURL))
        }

        guard !files.isEmpty else { return nil }
        files.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        for item in files {
            if let pathData = item.relativePath.data(using: .utf8) {
                hasher.update(data: pathData)
            }
            hasher.update(data: Data([0]))
            if let fileData = try? Data(contentsOf: item.url) {
                hasher.update(data: fileData)
            }
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Creates a `.aix`-compatible zip archive (`Payload/...`) from an installed source directory.
    static func archiveSourcePackage(at directoryURL: URL) -> Data? {
        let fm = FileManager.default
        guard let tempDir = fm.createTemporaryDirectory() else { return nil }
        defer { try? fm.removeItem(at: tempDir) }

        let payloadDir = tempDir.appendingPathComponent("Payload", isDirectory: true)
        let archiveURL = tempDir.appendingPathComponent("source.aix")
        do {
            try fm.copyItem(at: directoryURL, to: payloadDir)
            try fm.zipItem(at: payloadDir, to: archiveURL, shouldKeepParent: true, compressionMethod: .deflate)
            return try Data(contentsOf: archiveURL)
        } catch {
            LogManager.logger.error("SourcePackageArchiver.archiveSourcePackage: \(error)")
            return nil
        }
    }

    /// Installs a `.aix` zip archive `Data` into `SourceManager`.
    @discardableResult
    static func installSourcePackage(data: Data, expectedKey: String? = nil) async -> Bool {
        let fm = FileManager.default
        guard let tempDir = fm.createTemporaryDirectory() else { return false }
        defer { try? fm.removeItem(at: tempDir) }

        let fileName = (expectedKey ?? UUID().uuidString) + ".aix"
        let aixURL = tempDir.appendingPathComponent(fileName)
        do {
            try data.write(to: aixURL, options: .atomic)
        } catch {
            LogManager.logger.error("SourcePackageArchiver.installSourcePackage write error: \(error)")
            return false
        }
        let imported = await SourceManager.shared.importSource(from: aixURL)
        return imported != nil
    }
}
