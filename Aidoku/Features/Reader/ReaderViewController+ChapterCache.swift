//
//  ReaderViewController+ChapterCache.swift
//  Aidoku
//
//  Lifecycle management for per-chapter sequential preload caches:
//  - Auto-evicts previous chapter cache when the reader reaches page 2-3 of the next chapter.
//  - Cancels and removes the entire session cache when exiting the reader.
//

import AidokuRunner
import Foundation

struct ReaderChapterCacheCleanupState {
    var pendingCleanupChapterKeys: [String] = []
    var didTriggerExitCleanup = false
}

extension ReaderViewController {
    func handleChapterCacheDidSwitch(from oldChapter: AidokuRunner.Chapter, to newChapter: AidokuRunner.Chapter) {
        guard oldChapter.key != newChapter.key else { return }
        cancelHorizontalScrubForChapterSwitch()

        chapterCacheCleanupState.pendingCleanupChapterKeys.removeAll { $0 == newChapter.key }

        // Immediately release any older chapter that is already 2+ chapters behind.
        let olderKeys = chapterCacheCleanupState.pendingCleanupChapterKeys.filter { $0 != oldChapter.key }
        if !olderKeys.isEmpty {
            chapterCacheCleanupState.pendingCleanupChapterKeys.removeAll { $0 != oldChapter.key }
            for key in olderKeys {
                Task { [chapterLoader] in
                    await chapterLoader.cancelAndClearChapter(key)
                }
            }
        }

        if !chapterCacheCleanupState.pendingCleanupChapterKeys.contains(oldChapter.key) {
            chapterCacheCleanupState.pendingCleanupChapterKeys.append(oldChapter.key)
        }
    }

    func handleChapterCachePageProgress(page: Int, totalPages: Int) {
        guard !chapterCacheCleanupState.pendingCleanupChapterKeys.isEmpty, totalPages > 0 else { return }
        // Clean up the previous chapter once the user reaches page 2-3 of the new chapter
        // (page 3 for normal chapters >= 3 pages, page 2 for 2-page chapters).
        let cleanupThreshold = totalPages >= 3 ? 3 : 2
        guard page >= cleanupThreshold else { return }

        let currentKey = chapter.key
        let nextKey = getNextChapter()?.key
        let keysToClean = chapterCacheCleanupState.pendingCleanupChapterKeys.filter {
            $0 != currentKey && $0 != nextKey
        }
        chapterCacheCleanupState.pendingCleanupChapterKeys.removeAll { keysToClean.contains($0) }

        guard !keysToClean.isEmpty else { return }
        for key in keysToClean {
            Task { [chapterLoader] in
                await chapterLoader.cancelAndClearChapter(key)
            }
        }
        (reader as? ReaderWebtoonViewController)?.handlePreviousChapterCacheCleanedUp()
    }

    func cleanupReaderCacheOnExit() {
        cancelHorizontalScrubForChapterSwitch()
        guard !chapterCacheCleanupState.didTriggerExitCleanup else { return }
        chapterCacheCleanupState.didTriggerExitCleanup = true
        chapterCacheCleanupState.pendingCleanupChapterKeys.removeAll()
        Task { [temporaryPageStore, chapterLoader] in
            await temporaryPageStore.removeAll()
            await chapterLoader.cancelAllAndClear()
        }
    }

    func handlePreloadFullChapterDidChange() {
        let enabled = AppSettings.reader.preloadFullChapter.get()
        Task { [chapterLoader] in
            await chapterLoader.setFullChapterPreloadEnabled(enabled)
        }
    }
}
