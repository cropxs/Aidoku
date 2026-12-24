//
//  CoreDataManager+Manga.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/9/22.
//

import CoreData
import AidokuRunner

extension CoreDataManager {
    /// Remove all history objects.
    func clearManga(context: NSManagedObjectContext) {
        clear(request: MangaObject.fetchRequest(), context: context)
    }

    /// Gets all manga objects.
    func getManga(context: NSManagedObjectContext) -> [MangaObject] {
        (try? context.fetch(MangaObject.fetchRequest())) ?? []
    }

    @MainActor
    func getManga(mangaId: MangaIdentifier) -> MangaObject? {
        getManga(mangaId: mangaId, context: context)
    }

    /// Get a particular manga object.
    func getManga(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> MangaObject? {
        let request = MangaObject.fetchRequest()
        request.predicate = NSPredicate(format: "sourceId == %@ AND id == %@", mangaId.sourceKey, mangaId.mangaKey)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// Create a manga object.
    @discardableResult
    func createManga(
        _ manga: AidokuRunner.Manga,
        context: NSManagedObjectContext
    ) -> MangaObject {
        let object = MangaObject(context: context)
        object.load(from: manga, sourceId: manga.sourceKey)
        return object
    }

    func getOrCreateManga(
        _ manga: AidokuRunner.Manga,
        context: NSManagedObjectContext
    ) -> MangaObject {
        if let mangaObject = getManga(mangaId: manga.identifier, context: context) {
            return mangaObject
        }
        return createManga(manga, context: context)
    }

    @MainActor
    func hasManga(mangaId: MangaIdentifier) -> Bool {
        hasManga(mangaId: mangaId, context: context)
    }

    /// Check if a manga object exists.
    func hasManga(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> Bool {
        let request = MangaObject.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND sourceId == %@", mangaId.mangaKey, mangaId.sourceKey)
        request.fetchLimit = 1
        return (try? context.count(for: request)) ?? 0 > 0
    }

    /// Removes all manga and library objects matching the given identifier.
    func removeManga(mangaId: MangaIdentifier, context: NSManagedObjectContext) {
        let request = MangaObject.fetchRequest()
        request.predicate = NSPredicate(format: "sourceId == %@ AND id == %@", mangaId.sourceKey, mangaId.mangaKey)
        let objects = (try? context.fetch(request)) ?? []
        for object in objects {
            if object.fileInfo != nil {
                if let libraryObject = object.libraryObject {
                    context.delete(libraryObject)
                }
            } else {
                context.delete(object)
            }
        }

        // Also clear any orphaned/duplicate LibraryMangaObject still referencing this identifier.
        let libraryRequest = LibraryMangaObject.fetchRequest()
        libraryRequest.predicate = NSPredicate(format: "manga.sourceId == %@ AND manga.id == %@", mangaId.sourceKey, mangaId.mangaKey)
        for libraryObject in (try? context.fetch(libraryRequest)) ?? [] {
            context.delete(libraryObject)
        }
    }

    /// Set the cover image for a manga object.
    @discardableResult
    func setCover(
        mangaId: MangaIdentifier,
        coverUrl: String?,
        original: Bool = false,
    ) async -> String? {
        await container.performBackgroundTask { context in
            guard let object = self.getManga(
                mangaId: mangaId,
                context: context
            ) else {
                return nil
            }
            let originalCover = object.cover
            object.cover = coverUrl
            var editedKeys = EditedKeys(rawValue: object.editedKeys)
            if original {
                // if the cover is set to original, remove the cover edited key
                editedKeys.remove(.cover)
            } else {
                // otherwise, set the cover edited key
                editedKeys.insert(.cover)
            }
            object.editedKeys = editedKeys.rawValue
            do {
                try context.save()
                return originalCover
            } catch {
                LogManager.logger.error("CoreDataManager.setCover: \(error.localizedDescription)")
                return nil
            }
        }
    }

    func hasEditedKey(
        mangaId: MangaIdentifier,
        key: EditedKeys,
        context: NSManagedObjectContext
    ) -> Bool {
        guard let object = self.getManga(
            mangaId: mangaId,
            context: context
        ) else { return false }
        let editedKeys = EditedKeys(rawValue: object.editedKeys)
        return editedKeys.contains(key)
    }

    func isCoverLocked(mangaId: MangaIdentifier) async -> Bool {
        await container.performBackgroundTask { context in
            self.hasEditedKey(mangaId: mangaId, key: .cover, context: context)
        }
    }

    func isCoverLocked(mangaIds: [MangaIdentifier]) async -> Bool {
        guard !mangaIds.isEmpty else { return false }
        return await container.performBackgroundTask { context in
            mangaIds.allSatisfy { self.hasEditedKey(mangaId: $0, key: .cover, context: context) }
        }
    }

    func setCoverLocked(_ locked: Bool, mangaIds: [MangaIdentifier]) async {
        guard !mangaIds.isEmpty else { return }
        await container.performBackgroundTask { context in
            for mangaId in mangaIds {
                guard let object = self.getManga(mangaId: mangaId, context: context) else { continue }
                var editedKeys = EditedKeys(rawValue: object.editedKeys)
                if locked {
                    editedKeys.insert(.cover)
                } else {
                    editedKeys.remove(.cover)
                }
                object.editedKeys = editedKeys.rawValue
            }
            if context.hasChanges {
                try? context.save()
            }
        }
    }

    @discardableResult
    func updateMissingCover(mangaId: MangaIdentifier, coverUrl: String) async -> Bool {
        let trimmed = coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await container.performBackgroundTask { context in
            guard let object = self.getManga(mangaId: mangaId, context: context) else { return false }
            let editedKeys = EditedKeys(rawValue: object.editedKeys)
            guard !editedKeys.contains(.cover) else { return false }
            let existing = object.cover?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard existing.isEmpty else { return false }
            object.cover = trimmed
            do {
                try context.save()
                return true
            } catch {
                LogManager.logger.error("CoreDataManager.updateMissingCover: \(error.localizedDescription)")
                return false
            }
        }
    }

    // set the override flag to force update for already edited keys
    @discardableResult
    func updateMangaDetails(manga: Manga, override: Bool = false) async -> Manga? {
        await container.performBackgroundTask { context in
            guard let object = self.getManga(
                mangaId: manga.identifier,
                context: context
            ) else {
                return nil
            }
            object.load(from: manga, override: override)
            do {
                try context.save()
            } catch {
                LogManager.logger.error("CoreDataManager.updateMangaDetails: \(error)")
            }
            return object.toManga()
        }
    }

    @MainActor
    func getMangaSourceReadingMode(mangaId: MangaIdentifier) -> Int {
        getMangaSourceReadingMode(mangaId: mangaId, context: context)
    }

    func getMangaSourceReadingMode(mangaId: MangaIdentifier, context: NSManagedObjectContext) -> Int {
        let request = MangaObject.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND sourceId == %@", mangaId.mangaKey, mangaId.sourceKey)
        request.fetchLimit = 1
        request.propertiesToFetch = ["viewer"]
        return Int((try? context.fetch(request))?.first?.viewer ?? -1)
    }

    struct ChapterFilters {
        let flags: Int
        let language: String?
        let scanlators: [String]?
    }

    func getMangaChapterFilters(
        mangaId: MangaIdentifier,
        context: NSManagedObjectContext
    ) -> ChapterFilters {
        let request = MangaObject.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND sourceId == %@", mangaId.mangaKey, mangaId.sourceKey)
        request.fetchLimit = 1
        request.propertiesToFetch = ["chapterFlags", "langFilter", "scanlatorFilter"]
        let object = (try? context.fetch(request))?.first
        return ChapterFilters(
            flags: Int(object?.chapterFlags ?? 0),
            language: object?.langFilter,
            scanlators: object?.scanlatorFilter
        )
    }
}
