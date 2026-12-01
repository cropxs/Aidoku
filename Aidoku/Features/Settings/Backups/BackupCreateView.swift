//
//  BackupCreateView.swift
//  Aidoku
//
//  Created by Skitty on 9/28/25.
//

import SwiftUI

struct BackupCreateView: View {
    @State private var name = ""
    @State private var libraryEntries = true
    @State private var chapters = true
    @State private var tracking = true
    @State private var history = true
    @State private var readingSessions = true
    @State private var vocabulary = false
    @State private var updates = false
    @State private var categories = true
    @State private var settings = true
    @State private var sourceLists = true
    @State private var sourcePackages = true
    @State private var sensitiveSettings = false

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlatformNavigationStack {
            List {
                Section {
                    TextField(NSLocalizedString("BACKUP_NAME"), text: $name)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                } header: {
                    Text(NSLocalizedString("BACKUP_NAME"))
                }
                Section {
                    Toggle(NSLocalizedString("LIBRARY_ENTRIES"), isOn: $libraryEntries)
                    Toggle(NSLocalizedString("HISTORY"), isOn: $history)
                    Toggle(NSLocalizedString("CATEGORIES"), isOn: $categories)
                    Toggle(NSLocalizedString("TRACKING"), isOn: $tracking)
                    Toggle(NSLocalizedString("READING_SESSIONS"), isOn: $readingSessions)
                    Toggle(NSLocalizedString("VOCABULARY"), isOn: $vocabulary)
                } header: {
                    Text(NSLocalizedString("LIBRARY"))
                }
                Section {
                    Toggle(NSLocalizedString("SETTINGS"), isOn: $settings)
                    Toggle(NSLocalizedString("SOURCE_LISTS"), isOn: $sourceLists)
                    Toggle("已安装的漫画源包", isOn: $sourcePackages)
                    Toggle(NSLocalizedString("SENSITIVE_SETTINGS"), isOn: $sensitiveSettings)
                } header: {
                    Text(NSLocalizedString("SETTINGS"))
                } footer: {
                    Text("轻量备份仅包含书架索引、阅读进度、设置与漫画源，绝不备份封面、缓存或下载章节。")
                }
            }
            .navigationTitle(NSLocalizedString("CREATE_BACKUP"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoneButton {
                        Task {
                            await BackupManager.shared.saveNewBackup(
                                name: name,
                                options: .init(
                                    libraryEntries: libraryEntries,
                                    history: history,
                                    chapters: chapters,
                                    tracking: tracking,
                                    readingSessions: readingSessions,
                                    vocabulary: vocabulary,
                                    updates: updates,
                                    categories: categories,
                                    settings: settings,
                                    sourceLists: sourceLists,
                                    sensitiveSettings: sensitiveSettings,
                                    sourcePackages: sourcePackages
                                )
                            )
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}
