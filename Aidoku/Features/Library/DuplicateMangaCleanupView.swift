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
    let latestChapterNumber: Float?
    let source: AidokuRunner.Source?
}

struct DuplicateMangaGroup: Identifiable, Sendable {
    var id: String { normalizedTitle }
    let normalizedTitle: String
    let displayTitle: String
    var items: [DuplicateMangaItem]
}

@MainActor
private final class DuplicateMangaCleanupViewModel: ObservableObject {
    @Published var groups: [DuplicateMangaGroup] = []
    @Published var isLoading = false
    @Published var deletingKey: String?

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

        let statsByKey: [String: (cover: String?, unread: Int, totalChapters: Int)] =
            await CoreDataManager.shared.container.performBackgroundTask { context in
                var map: [String: (String?, Int, Int)] = [:]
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
                    let total = CoreDataManager.shared.getChapters(mangaId: identifier, context: context).count
                    map[key] = (mangaObject?.cover, unread, total)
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

                return DuplicateMangaItem(
                    key: entry.key,
                    identifier: entry.identifier,
                    title: entry.title,
                    coverUrl: cover,
                    sourceName: sourceName,
                    unreadCount: stats?.unread ?? 0,
                    chapterCount: stats?.totalChapters ?? 0,
                    latestChapterNumber: entry.latestChapterNumber,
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

    func deleteItem(_ item: DuplicateMangaItem) async {
        deletingKey = item.key
        defer { deletingKey = nil }

        await MangaManager.shared.removeFromLibrary(mangaId: item.identifier)

        withAnimation {
            groups = groups.compactMap { group in
                var updated = group
                updated.items.removeAll { $0.key == item.key }
                return updated.items.count > 1 ? updated : nil
            }
        }
    }
}

struct DuplicateMangaCleanupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = DuplicateMangaCleanupViewModel()
    @State private var pendingDeletion: DuplicateMangaItem?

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
                                    pendingDeletion = item
                                }
                            }
                        } header: {
                            Text("\(group.displayTitle) (\(group.items.count))")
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
                    dismiss()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await viewModel.loadDuplicates() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(viewModel.isLoading || viewModel.deletingKey != nil)
            }
        }
        .refreshable {
            await viewModel.loadDuplicates()
        }
        .task {
            await viewModel.loadDuplicates()
        }
        .alert(
            NSLocalizedString("DEDUPLICATE_DELETE_CONFIRM_TITLE"),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingDeletion = nil
                    }
                }
            ),
            presenting: pendingDeletion
        ) { item in
            Button(NSLocalizedString("CANCEL"), role: .cancel) {
                pendingDeletion = nil
            }
            Button(NSLocalizedString("DELETE"), role: .destructive) {
                pendingDeletion = nil
                Task { await viewModel.deleteItem(item) }
            }
        } message: { item in
            Text(
                String(
                    format: NSLocalizedString("DEDUPLICATE_DELETE_CONFIRM_MESSAGE"),
                    item.sourceName,
                    item.title
                )
            )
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
                    .lineLimit(1)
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
        if let latest = item.latestChapterNumber {
            let formatted = latest.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(latest))
                : String(latest)
            parts.append(String(format: NSLocalizedString("DEDUPLICATE_LAST_READ_FORMAT"), formatted))
        }
        return parts.joined(separator: " · ")
    }
}
