//
//  ReaderPagedViewModel.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/15/22.
//

import Foundation
import AidokuRunner

@MainActor
class ReaderPagedViewModel {
    let source: AidokuRunner.Source?
    let manga: AidokuRunner.Manga
    let temporaryPageStore: ReaderTemporaryPageStore?

    var chapter: AidokuRunner.Chapter?
    var pages: [Page] = []

    var preloadedChapter: AidokuRunner.Chapter?
    var preloadedPages: [Page] = []
    private var inFlightPageList: (chapterKey: String, task: Task<[Page], Never>)?

    init(
        source: AidokuRunner.Source?,
        manga: AidokuRunner.Manga,
        temporaryPageStore: ReaderTemporaryPageStore? = nil
    ) {
        self.source = source
        self.manga = manga
        self.temporaryPageStore = temporaryPageStore
    }

    func loadPages(chapter: AidokuRunner.Chapter) async {
        if preloadedChapter == chapter, !preloadedPages.isEmpty {
            pages = preloadedPages
            preloadedPages = []
            preloadedChapter = nil
        } else {
            // Don't stash the old chapter's pages as "preloaded" for the
            // new chapter: Page holds decoded UIImages for embedded /
            // split pages, so that stash kept a whole extra chapter of
            // images in memory until the next preload overwrote it, and
            // it was mislabelled as the new chapter's preload anyway.
            // Going back re-fetches the page list (images come from the
            // isolated chapter disk cache, so they are not re-downloaded).
            self.chapter = chapter
            pages = await fetchPagesCoalesced(chapter: chapter)
        }
    }

    @discardableResult
    func preload(chapter: AidokuRunner.Chapter) async -> [Page] {
        guard preloadedChapter != chapter || preloadedPages.isEmpty else { return preloadedPages }
        preloadedChapter = nil
        preloadedPages = []
        let pages = await fetchPagesCoalesced(chapter: chapter)
        guard !pages.isEmpty else { return [] }
        preloadedPages = pages
        preloadedChapter = chapter
        return pages
    }

    /// Coalesces concurrent `preload` (e.g. triggered at >= 65% progress) and explicit
    /// `loadPages` calls for the same chapter into a single `source.getPageList` request.
    private func fetchPagesCoalesced(chapter: AidokuRunner.Chapter) async -> [Page] {
        if let existing = inFlightPageList, existing.chapterKey == chapter.key {
            return await existing.task.value
        }
        let task = Task<[Page], Never> { [weak self] in
            guard let self else { return [] }
            return await self.getPages(chapter: chapter)
        }
        inFlightPageList = (chapter.key, task)
        let result = await task.value
        if inFlightPageList?.chapterKey == chapter.key, inFlightPageList?.task == task {
            inFlightPageList = nil
        }
        return result
    }

    private func getPages(chapter: AidokuRunner.Chapter) async -> [Page] {
        let sourceId = source?.key ?? manga.sourceKey
        let identifier = ChapterIdentifier(
            sourceKey: sourceId,
            mangaKey: manga.key,
            chapterKey: chapter.key
        )
        let language = chapter.language ?? source?.languages.first
        let isDownloaded = DownloadManager.shared.isChapterDownloaded(chapter: identifier)
        if isDownloaded {
            return await DownloadManager.shared.getDownloadedPages(for: identifier)
                .enumerated()
                .map { idx, page in
                    page.toOld(
                        sourceId: sourceId,
                        chapterId: chapter.key,
                        index: idx,
                        language: language
                    )
                }
        } else {
            guard let source else { return [] }
            let manga = self.manga
            await ReaderNetworkRecovery.shared.beginChapterPageListFetch()
            defer {
                Task {
                    await ReaderNetworkRecovery.shared.endChapterPageListFetch()
                }
            }
            var fetchedPages = await ReaderNetworkRecovery.withTimeout(nanoseconds: 20_000_000_000) {
                try? await source.getPageList(manga: manga, chapter: chapter)
            }
            if fetchedPages?.isEmpty ?? true {
                // Recover stalled/trapped WASM runtime or stale HTTP/2 connection and retry once.
                await ReaderNetworkRecovery.shared.recoverSourceIfNeeded(source, allowDuringPageListFetch: true)
                fetchedPages = await ReaderNetworkRecovery.withTimeout(nanoseconds: 20_000_000_000) {
                    try? await source.getPageList(manga: manga, chapter: chapter)
                }
            }
            guard var sourcePages = fetchedPages, !sourcePages.isEmpty else {
                return []
            }

            var pages: [Page] = []
            pages.reserveCapacity(sourcePages.count)

            // iterate in reverse so pages with image data are dropped
            while let sourcePage = sourcePages.popLast() {
                let pageIndex = sourcePages.count
                var page = sourcePage.toOld(
                    sourceId: sourceId,
                    chapterId: chapter.key,
                    index: pageIndex,
                    language: language
                )
                if
                    let temporaryPageStore,
                    let image = page.image,
                    let fileURL = await temporaryPageStore.store(
                        image,
                        chapterKey: chapter.key,
                        pageIndex: pageIndex
                    )
                {
                    page.image = nil
                    page.imageURL = fileURL.absoluteString
                }
                pages.append(page)
            }

            return pages.reversed()
        }
    }
}
