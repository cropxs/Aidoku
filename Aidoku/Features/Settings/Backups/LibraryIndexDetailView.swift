//
//  LibraryIndexDetailView.swift
//  Aidoku
//
//  Displays indexed library manga, detected cross-source duplicate titles,
//  and latest reading progress per entry.
//

import SwiftUI

struct LibraryIndexDetailView: View {
    @State private var entries: [LibraryMangaIndexEntry] = []
    @State private var duplicateGroups: [[LibraryMangaIndexEntry]] = []
    @State private var searchText = ""
    @State private var isRebuilding = false

    @Environment(\.dismiss) private var dismiss

    private var filteredEntries: [LibraryMangaIndexEntry] {
        let sorted = entries.sorted {
            ($0.latestReadDate ?? $0.lastRead ?? $0.dateAdded) > ($1.latestReadDate ?? $1.lastRead ?? $1.dateAdded)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.title.lowercased().contains(query) || $0.sourceId.lowercased().contains(query)
        }
    }

    var body: some View {
        PlatformNavigationStack {
            List {
                if !duplicateGroups.isEmpty {
                    Section {
                        ForEach(duplicateGroups.indices, id: \.self) { idx in
                            let group = duplicateGroups[idx]
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.first?.title ?? "")
                                    .font(.headline)
                                Text("重复来源（\(group.count) 个）：" + group.map(\.sourceId).joined(separator: " / "))
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("检测到同名重复漫画（\(duplicateGroups.count) 组）")
                    }
                }

                Section {
                    ForEach(filteredEntries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.title)
                                    .font(.body)
                                    .lineLimit(1)
                                Spacer()
                                Text(entry.sourceId)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            if let progressSummary = progressText(for: entry) {
                                Text(progressSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("暂无阅读记录")
                                    .font(.caption)
                                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("已索引漫画（\(filteredEntries.count)）")
                }
            }
            .searchable(text: $searchText, prompt: "搜索书架索引")
            .navigationTitle("书架索引")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        rebuild()
                    } label: {
                        if isRebuilding {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isRebuilding)
                }
            }
            .task {
                await reload()
            }
        }
    }

    private func reload() async {
        entries = await LibraryIndexStore.shared.allEntries()
        duplicateGroups = await LibraryIndexStore.shared.duplicateTitleGroups()
    }

    private func rebuild() {
        isRebuilding = true
        Task {
            _ = await LibraryIndexStore.shared.rebuildFromCoreData()
            await reload()
            isRebuilding = false
        }
    }

    private func progressText(for entry: LibraryMangaIndexEntry) -> String? {
        guard entry.latestChapterId != nil else { return nil }
        var parts: [String] = []
        if let chNum = entry.latestChapterNumber {
            let formatted = chNum.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(chNum)) : String(chNum)
            parts.append("第 \(formatted) 话")
        } else if let chTitle = entry.latestChapterTitle, !chTitle.isEmpty {
            parts.append(chTitle)
        }
        if entry.latestReadCompleted == true {
            parts.append("已读完")
        } else if let page = entry.latestReadPage, page > 0 {
            if let total = entry.latestReadTotal, total > 0 {
                parts.append("第 \(page)/\(total) 页")
            } else {
                parts.append("第 \(page) 页")
            }
        }
        if let date = entry.latestReadDate {
            parts.append(DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short))
        }
        return parts.joined(separator: " · ")
    }
}
