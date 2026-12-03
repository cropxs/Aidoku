//
//  DuplicateMangaCleanupView.swift
//  Aidoku
//
//  Lists duplicate-title manga currently in the library with source info,
//  top-left unread chapter badge, and manual per-item deletion.
//

import AidokuRunner
import CoreData
import SwiftUI

struct DuplicateMangaItem: Identifiable, Sendable {
    var id: String { key }
    let key: String
    let identifier: MangaIdentifier
    let title: String
    let coverUrl: String?
    let sourceName: String
    let unreadCount: Int
    let chapterCount: Int
    let completedCount: Int
    let highestReadChapterNumber: Float?
    let latestChapterNumber: Float?
    let hasProgress: Bool
    let source: AidokuRunner.Source?
}

struct DuplicateMangaGroup: Identifiable, Sendable {
    var id: String { normalizedTitle }
    let normalizedTitle: String
    let displayTitle: String
    var items: [DuplicateMangaItem]

    var hasAnyProgress: Bool {
        items.contains(where: \.hasProgress)
    }
}

private struct DuplicateItemStats: Sendable {
    let cover: String?
    let unread: Int
    let totalChapters: Int
    let completedCount: Int
    let highestReadChapter: Float?
    let hasProgress: Bool
}

@MainActor
private final class DuplicateMangaCleanupViewModel: ObservableObject {
    @Published var groups: [DuplicateMangaGroup] = []
    @Published var isLoading = false
    @Published var deletingKey: String?
    @Published var mergingGroupId: String?
    @Published var statusMessage: String?

    func loadDuplicates() async {
        isLoading = true
        defer { isLoading = false }

        _ = await LibraryIndexStore.shared.rebuildFromCoreData()
        let rawGroups = await LibraryIndexStore.shared.duplicateTitleGroups()
        await SourceManager.shared.waitForSourcesLoad()

        let allIdentifiers = rawGroups.flatMap { $0.map(\.identifier) }
        guard !allIdentifiers.isEmpty else {
            groups = []
            return
        }

        let statsByKey: [String: DuplicateItemStats] =
            await CoreDataManager.shared.container.performBackgroundTask { context in
                var map: [String: DuplicateItemStats] = [:]
                for identifier in allIdentifiers {
                    let key = LibraryIndexStore.makeKey(
                        sourceId: identifier.sourceKey,
                        mangaId: identifier.mangaKey
                    )
                    let mangaObject = CoreDataManager.shared.getManga(mangaId: identifier, context: context)
                    let filters = CoreDataManager.shared.getMangaChapterFilters(mangaId: identifier, context: context)
                    let unread = CoreDataManager.shared.unreadCount(
                        mangaId: identifier,
                        lang: filters.language,
                        scanlators: filters.scanlators,
                        context: context
                    )
                    let chapters = CoreDataManager.shared.getChapters(mangaId: identifier, context: context)
                    let chaptersById = Dictionary(grouping: chapters, by: \.id).compactMapValues(\.first)
                    let histories = CoreDataManager.shared.getHistoryForManga(mangaId: identifier, context: context)
                    let completedCount = histories.filter(\.completed).count
                    let highestReadChapter = histories
                        .filter { $0.completed || $0.progress > 0 }
                        .compactMap { history -> Float? in
                            let ch = history.chapter ?? chaptersById[history.chapterId]
                            return ch?.chapter?.floatValue
                        }
                        .max()
                    let libraryObj = CoreDataManager.shared.getLibraryManga(mangaId: identifier, context: context)
                    let hasProgress = completedCount > 0
                        || histories.contains(where: { $0.progress > 0 })
                        || libraryObj?.lastRead != nil

                    map[key] = DuplicateItemStats(
                        cover: mangaObject?.cover,
                        unread: unread,
                        totalChapters: chapters.count,
                        completedCount: completedCount,
                        highestReadChapter: highestReadChapter,
                        hasProgress: hasProgress
                    )
                }
                return map
            }

        var loadedGroups: [DuplicateMangaGroup] = []
        for entries in rawGroups where entries.count > 1 {
            let items: [DuplicateMangaItem] = entries.map { entry in
                let source = SourceManager.shared.store.source(for: entry.sourceId)
                let fallbackSourceName = entry.sourceId == LocalSourceRunner.sourceKey
                    ? NSLocalizedString("LOCAL_FILES")
                    : entry.sourceId
                let sourceName = source?.name ?? fallbackSourceName
                let stats = statsByKey[entry.key]
                let cover = (stats?.cover?.isEmpty == false ? stats?.cover : nil) ?? entry.cover
                let highest = stats?.highestReadChapter ?? entry.latestChapterNumber

                return DuplicateMangaItem(
                    key: entry.key,
                    identifier: entry.identifier,
                    title: entry.title,
                    coverUrl: cover,
                    sourceName: sourceName,
                    unreadCount: stats?.unread ?? 0,
                    chapterCount: stats?.totalChapters ?? 0,
                    completedCount: stats?.completedCount ?? 0,
                    highestReadChapterNumber: highest,
                    latestChapterNumber: entry.latestChapterNumber,
                    hasProgress: stats?.hasProgress ?? false,
                    source: source
                )
            }
            if items.count > 1 {
                loadedGroups.append(
                    DuplicateMangaGroup(
                        normalizedTitle: entries[0].normalizedTitle,
                        displayTitle: entries[0].title,
                        items: items
                    )
                )
            }
        }
        groups = loadedGroups
    }

    func deleteItem(_ item: DuplicateMangaItem, mergeIntoGroup group: DuplicateMangaGroup? = nil) async {
        deletingKey = item.key
        defer { deletingKey = nil }

        var mergedChapters = 0
        if let group {
            let targets = group.items.filter { $0.key != item.key }
            for target in targets {
                mergedChapters += await CoreDataManager.shared.mergeReadingProgress(
                    from: item.identifier,
                    to: target.identifier
                )
            }
        }

        await MangaManager.shared.removeFromLibrary(mangaId: item.identifier)

        if group != nil {
            _ = await LibraryIndexStore.shared.rebuildFromCoreData()
            NotificationCenter.default.post(name: .updateHistory, object: nil)
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            GitHubSyncManager.shared.scheduleSync()
            if mergedChapters > 0 {
                statusMessage = String(
                    format: NSLocalizedString("DEDUPLICATE_MERGED_AND_DELETED_FORMAT"),
                    item.sourceName,
                    mergedChapters
                )
            }
        }

        if group != nil {
            await loadDuplicates()
        } else {
            withAnimation {
                groups = groups.compactMap { currentGroup in
                    var updated = currentGroup
                    updated.items.removeAll { $0.key == item.key }
                    return updated.items.count > 1 ? updated : nil
                }
            }
        }
    }

    func alignProgress(in group: DuplicateMangaGroup) async {
        mergingGroupId = group.id
        defer { mergingGroupId = nil }

        var totalMerged = 0
        for sourceItem in group.items where sourceItem.hasProgress {
            for targetItem in group.items where targetItem.key != sourceItem.key {
                totalMerged += await CoreDataManager.shared.mergeReadingProgress(
                    from: sourceItem.identifier,
                    to: targetItem.identifier
                )
            }
        }

        _ = await LibraryIndexStore.shared.rebuildFromCoreData()
        NotificationCenter.default.post(name: .updateHistory, object: nil)
        NotificationCenter.default.post(name: .updateLibrary, object: nil)
        GitHubSyncManager.shared.scheduleSync()
        await loadDuplicates()

        statusMessage = totalMerged > 0
            ? String(format: NSLocalizedString("DEDUPLICATE_SYNC_PROGRESS_DONE_FORMAT"), totalMerged)
            : NSLocalizedString("DEDUPLICATE_SYNC_PROGRESS_UP_TO_DATE")
    }
}

struct DuplicateMangaCleanupView: View {
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = DuplicateMangaCleanupViewModel()
    @State private var pendingDeletion: (item: DuplicateMangaItem, group: DuplicateMangaGroup)?

    var body: some View {
        Group {
            if viewModel.isLoading && viewModel.groups.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(NSLocalizedString("DEDUPLICATE_SCANNING"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.groups.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text(NSLocalizedString("DEDUPLICATE_NO_ITEMS_TITLE"))
                        .font(.headline)
                    Text(NSLocalizedString("DEDUPLICATE_NO_ITEMS_SUBTITLE"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(viewModel.groups) { group in
                        Section {
                            ForEach(group.items) { item in
                                DuplicateMangaRow(
                                    item: item,
                                    isDeleting: viewModel.deletingKey == item.key
                                ) {
                                    pendingDeletion = (item, group)
                                }
                            }
                        } header: {
                            HStack {
                                Text("\(group.displayTitle) (\(group.items.count))")
                                Spacer()
                                if group.hasAnyProgress {
                                    Button {
                                        Task { await viewModel.alignProgress(in: group) }
                                    } label: {
                                        if viewModel.mergingGroupId == group.id {
                                            ProgressView()
                                                .scaleEffect(0.75)
                                        } else {
                                            Text(NSLocalizedString("DEDUPLICATE_SYNC_PROGRESS"))
                                                .font(.caption)
                                        }
                                    }
                                    .disabled(viewModel.mergingGroupId != nil || viewModel.deletingKey != nil)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(NSLocalizedString("DEDUPLICATE_LIBRARY"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(NSLocalizedString("DONE")) {
                    if let onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await viewModel.loadDuplicates() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(viewModel.isLoading || viewModel.deletingKey != nil || viewModel.mergingGroupId != nil)
            }
        }
        .refreshable {
            await viewModel.loadDuplicates()
        }
        .task {
            await viewModel.loadDuplicates()
        }
        .confirmationDialog(
            NSLocalizedString("DEDUPLICATE_DELETE_CONFIRM_TITLE"),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingDeletion = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { selection in
            if selection.item.hasProgress && selection.group.items.count > 1 {
                Button(NSLocalizedString("DEDUPLICATE_MERGE_AND_DELETE")) {
                    pendingDeletion = nil
                    Task {
                        await viewModel.deleteItem(selection.item, mergeIntoGroup: selection.group)
                    }
                }
                Button(NSLocalizedString("DEDUPLICATE_DELETE_WITHOUT_MERGE"), role: .destructive) {
                    pendingDeletion = nil
                    Task { await viewModel.deleteItem(selection.item) }
                }
            } else {
                Button(NSLocalizedString("DELETE"), role: .destructive) {
                    pendingDeletion = nil
                    Task { await viewModel.deleteItem(selection.item) }
                }
            }
            Button(NSLocalizedString("CANCEL"), role: .cancel) {
                pendingDeletion = nil
            }
        } message: { selection in
            if selection.item.hasProgress && selection.group.items.count > 1 {
                Text(
                    String(
                        format: NSLocalizedString("DEDUPLICATE_MERGE_DELETE_MESSAGE"),
                        selection.item.sourceName,
                        selection.item.title
                    )
                )
            } else {
                Text(
                    String(
                        format: NSLocalizedString("DEDUPLICATE_DELETE_CONFIRM_MESSAGE"),
                        selection.item.sourceName,
                        selection.item.title
                    )
                )
            }
        }
        .alert(
            NSLocalizedString("DEDUPLICATE_LIBRARY"),
            isPresented: Binding(
                get: { viewModel.statusMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        viewModel.statusMessage = nil
                    }
                }
            )
        ) {
            Button(NSLocalizedString("OK"), role: .cancel) {
                viewModel.statusMessage = nil
            }
        } message: {
            Text(viewModel.statusMessage ?? "")
        }
    }
}

private struct DuplicateMangaRow: View {
    let item: DuplicateMangaItem
    let isDeleting: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack(alignment: .topLeading) {
                SourceImageView(
                    source: item.source,
                    imageUrl: item.coverUrl ?? "",
                    width: 60,
                    height: 86,
                    downsampleWidth: 60
                )
                .frame(width: 60, height: 86)
                .background(Color(uiColor: .secondarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color(uiColor: .quaternarySystemFill), lineWidth: 1)
                )

                if item.unreadCount > 0 {
                    Text("\(item.unreadCount)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .frame(height: 20)
                        .background(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                HStack(spacing: 4) {
                    Image(systemName: "books.vertical")
                        .font(.caption2)
                    Text(String(format: NSLocalizedString("DEDUPLICATE_SOURCE_FORMAT"), item.sourceName))
                        .font(.caption)
                        .lineLimit(1)
                }
                .foregroundColor(.accentColor)

                Text(subtitleSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button(role: .destructive, action: onDelete) {
                if isDeleting {
                    ProgressView()
                } else {
                    Label(NSLocalizedString("DELETE"), systemImage: "trash")
                        .font(.caption.weight(.medium))
                }
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(isDeleting)
        }
        .padding(.vertical, 4)
    }

    private var subtitleSummary: String {
        var parts: [String] = []
        if item.chapterCount > 0 {
            parts.append(String(format: NSLocalizedString("DEDUPLICATE_CHAPTER_COUNT_FORMAT"), item.chapterCount))
        }
        if item.completedCount > 0 {
            parts.append(String(format: NSLocalizedString("DEDUPLICATE_COMPLETED_COUNT_FORMAT"), item.completedCount))
        }
        if let latest = item.highestReadChapterNumber {
            let formatted = latest.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(latest))
                : String(latest)
            parts.append(String(format: NSLocalizedString("DEDUPLICATE_LAST_READ_FORMAT"), formatted))
        }
        return parts.joined(separator: " · ")
    }
}
