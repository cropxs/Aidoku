//
//  SearchContentView+ViewModel.swift
//  Aidoku
//
//  Created by Skitty on 11/14/25.
//

import AidokuRunner
import SwiftUI

extension SearchContentView {
    @MainActor
    class ViewModel: ObservableObject {
        struct SearchResult: Identifiable, Equatable {
            let source: AidokuRunner.Source
            let result: AidokuRunner.MangaPageResult

            var id: String { source.id }

            static func == (lhs: SearchResult, rhs: SearchResult) -> Bool {
                lhs.id == rhs.id
            }
        }

        enum FailureReason: Equatable, Sendable {
            case timeout
            case failed
        }

        struct FailedSource: Identifiable, Equatable {
            let source: AidokuRunner.Source
            let reason: FailureReason

            var id: String { source.key }

            static func == (lhs: FailedSource, rhs: FailedSource) -> Bool {
                lhs.id == rhs.id && lhs.reason == rhs.reason
            }
        }

        private enum SourceSearchOutcome: Sendable {
            case success(AidokuRunner.MangaPageResult)
            case timeout
            case failed
        }

        var sources: [AidokuRunner.Source] = []
        var filters: [FilterValue] = []

        @Published var results: [SearchResult] = []
        @Published var failedSources: [FailedSource] = []
        @Published var retryingSourceKeys: Set<String> = []
        @Published var history: [String] = []
        @Published var pinnedSourceKeys: [String] = []
        @Published var isLoading: Bool = false

        static let maxHistoryEntries = 20
        static let pinnedSourcesDefaultsKey = "Search.pinnedSourceIds"
        private static let perSourceTimeoutNs: UInt64 = 8_000_000_000

        private var searchQuery: String = ""
        private var searchTask: Task<Void, Never>?

        var resultsIsEmpty: Bool {
            !results.contains(where: { !$0.result.entries.isEmpty })
        }

        init() {
            history = UserDefaults.standard.stringArray(forKey: "Search.history") ?? []
            pinnedSourceKeys = UserDefaults.standard.stringArray(forKey: Self.pinnedSourcesDefaultsKey) ?? []
        }

        func isSourcePinned(_ sourceKey: String) -> Bool {
            pinnedSourceKeys.contains(sourceKey)
        }

        func togglePinSource(_ sourceKey: String) {
            var updated = pinnedSourceKeys
            if let index = updated.firstIndex(of: sourceKey) {
                updated.remove(at: index)
            } else {
                updated.append(sourceKey)
            }
            pinnedSourceKeys = updated
            UserDefaults.standard.set(updated, forKey: Self.pinnedSourcesDefaultsKey)
            GitHubSyncManager.shared.scheduleSync()
            withAnimation {
                sortResultsByPinned()
            }
        }
    }
}

extension SearchContentView.ViewModel {
    func search(query: String, delay: Bool) {
        if !delay {
            updateHistory(query: query)
        }

        if query.isEmpty {
            searchTask?.cancel()
            searchQuery = ""
            failedSources = []
            retryingSourceKeys = []
            isLoading = false
            return
        }

        guard searchQuery != query else { return }
        searchTask?.cancel()
        isLoading = true
        searchTask = Task {
            if delay {
                try? await Task.sleep(nanoseconds: 3_000_000_000) // wait 1s
            }
            guard !Task.isCancelled else { return }
            searchQuery = query
            await fetchData(query: query)
        }
    }

    func clearHistory() {
        UserDefaults.standard.removeObject(forKey: "Search.history")
        withAnimation {
            history = []
        }
    }

    func removeHistory(item: String) {
        if let index = history.firstIndex(of: item) {
            withAnimation {
                _ = history.remove(at: index)
            }
            UserDefaults.standard.set(history, forKey: "Search.history")
        }
    }

    func updateFilters(_ filters: [FilterValue]) {
        self.filters = filters
        if !searchQuery.isEmpty {
            searchTask?.cancel()
            searchTask = Task {
                isLoading = true

                let filteredSources: [AidokuRunner.Source] = filteredSources()

                // remove filtered out sources
                results.removeAll { result in
                    !filteredSources.contains(where: { $0.key == result.source.key })
                }
                failedSources.removeAll { failed in
                    !filteredSources.contains(where: { $0.key == failed.source.key })
                }

                // add sources that weren't included before
                let newSources = filteredSources.filter { source in
                    !results.contains(where: { $0.source.key == source.key })
                        && !failedSources.contains(where: { $0.source.key == source.key })
                }
                await appendFetchedData(query: searchQuery, sources: newSources)
            }
        }
    }

    func retrySource(_ source: AidokuRunner.Source) {
        let query = searchQuery
        guard !query.isEmpty, !retryingSourceKeys.contains(source.key) else { return }
        retryingSourceKeys.insert(source.key)
        let timeoutNs = Self.perSourceTimeoutNs

        Task {
            let outcome = await Self.searchWithTimeout(source: source, query: query, timeoutNs: timeoutNs)
            retryingSourceKeys.remove(source.key)
            guard searchQuery == query else { return }

            switch outcome {
                case .success(let page):
                    failedSources.removeAll { $0.source.key == source.key }
                    results.removeAll { $0.source.key == source.key }
                    results.append(.init(source: source, result: page))
                    sortResultsByPinned()
                case .timeout:
                    upsertFailedSource(source, reason: .timeout)
                case .failed:
                    upsertFailedSource(source, reason: .failed)
            }
        }
    }

    func retryAllFailedSources() {
        let targets = failedSources.map(\.source)
        for source in targets {
            retrySource(source)
        }
    }

    private func upsertFailedSource(_ source: AidokuRunner.Source, reason: FailureReason) {
        if let idx = failedSources.firstIndex(where: { $0.source.key == source.key }) {
            failedSources[idx] = FailedSource(source: source, reason: reason)
        } else {
            failedSources.append(FailedSource(source: source, reason: reason))
        }
    }
}

extension SearchContentView.ViewModel {
    private func updateHistory(query: String) {
        guard !query.isEmpty else { return }

        var newHistory = history

        if let index = newHistory.firstIndex(of: query) {
            newHistory.remove(at: index)
        }
        newHistory.append(query)

        if newHistory.count > Self.maxHistoryEntries {
            newHistory.remove(at: 0)
        }

        UserDefaults.standard.set(newHistory, forKey: "Search.history")
        withAnimation {
            history = newHistory
        }
    }

    private func filteredSources() -> [AidokuRunner.Source] {
        let filtered = sources.filter { source in
            for filter in filters {
                switch filter {
                    case .multiselect(let id, let included, let excluded):
                        switch id {
                            case "contentRating":
                                let includedRatings = included.compactMap { SourceContentRating(string: $0) }
                                let excludedRatings = excluded.compactMap { SourceContentRating(string: $0) }
                                let sourceRating = source.contentRating
                                if !includedRatings.isEmpty && !includedRatings.contains(sourceRating) {
                                    return false
                                } else if !excludedRatings.isEmpty && excludedRatings.contains(sourceRating) {
                                    return false
                                }
                            case "languages":
                                let sourceLanguages = source.getSelectedLanguages()
                                if !included.isEmpty && !sourceLanguages.contains(where: { included.contains($0) }) {
                                    return false
                                } else if !excluded.isEmpty && sourceLanguages.contains(where: { excluded.contains($0) }) {
                                    return false
                                }
                            case "sources":
                                let sourceKey = source.key
                                if !included.isEmpty && !included.contains(sourceKey) {
                                    return false
                                } else if !excluded.isEmpty && excluded.contains(sourceKey) {
                                    return false
                                }
                            default:
                                continue
                        }
                    default:
                        continue
                }
            }
            return true
        }
        return sortSourcesByPinned(filtered)
    }

    private func sortSourcesByPinned(_ list: [AidokuRunner.Source]) -> [AidokuRunner.Source] {
        let rankByKey = Dictionary(
            uniqueKeysWithValues: pinnedSourceKeys.enumerated().map { ($0.element, $0.offset) }
        )
        return list.enumerated().sorted { lhs, rhs in
            let lhsRank = rankByKey[lhs.element.key]
            let rhsRank = rankByKey[rhs.element.key]
            switch (lhsRank, rhsRank) {
                case let (.some(lRank), .some(rRank)):
                    return lRank < rRank
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private func sortResultsByPinned() {
        let rankByKey = Dictionary(
            uniqueKeysWithValues: pinnedSourceKeys.enumerated().map { ($0.element, $0.offset) }
        )
        results = results.enumerated().sorted { lhs, rhs in
            let lhsRank = rankByKey[lhs.element.source.key]
            let rhsRank = rankByKey[rhs.element.source.key]
            switch (lhsRank, rhsRank) {
                case let (.some(lRank), .some(rRank)):
                    return lRank < rRank
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private nonisolated static func searchWithTimeout(
        source: AidokuRunner.Source,
        query: String,
        timeoutNs: UInt64
    ) async -> SourceSearchOutcome {
        await withTaskGroup(of: SourceSearchOutcome.self) { group in
            group.addTask {
                do {
                    let page = try await source.getSearchMangaList(query: query, page: 1, filters: [])
                    return .success(page)
                } catch {
                    return .failed
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: timeoutNs)
                    return .timeout
                } catch {
                    return .failed
                }
            }
            let first = await group.next() ?? .failed
            group.cancelAll()
            return first
        }
    }

    private func fetchData(query: String) async {
        results = []
        failedSources = []
        retryingSourceKeys = []

        guard !query.isEmpty else { return }

        let sources = filteredSources()
        await appendFetchedData(query: query, sources: sources)
    }

    private func appendFetchedData(query: String, sources: [AidokuRunner.Source]) async {
        // sources freeze if we run too many tasks concurrently, so we limit it
        let maxConcurrentTasks = 3
        let timeoutNs = Self.perSourceTimeoutNs

        await withTaskGroup(of: (AidokuRunner.Source, SourceSearchOutcome).self) { group in
            // add the initial tasks to the group
            for i in 0..<min(sources.count, maxConcurrentTasks) {
                let source = sources[i]
                group.addTask {
                    (source, await Self.searchWithTimeout(source: source, query: query, timeoutNs: timeoutNs))
                }
            }

            var index = maxConcurrentTasks
            while let (source, outcome) = await group.next() {
                if index < sources.count && !Task.isCancelled {
                    // once a task completes, we can start a new one if there are still sources left
                    let source = sources[index]
                    group.addTask {
                        (source, await Self.searchWithTimeout(source: source, query: query, timeoutNs: timeoutNs))
                    }
                    index += 1
                }
                guard !Task.isCancelled else { return }
                switch outcome {
                    case .success(let result):
                        results.append(.init(source: source, result: result))
                        sortResultsByPinned()
                    case .timeout:
                        upsertFailedSource(source, reason: .timeout)
                    case .failed:
                        upsertFailedSource(source, reason: .failed)
                }
            }
        }

        isLoading = false
    }
}
