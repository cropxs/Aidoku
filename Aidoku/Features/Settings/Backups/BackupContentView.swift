//
//  BackupContentView.swift
//  Aidoku
//
//  Created by Skitty on 9/28/25.
//

import SwiftUI

struct BackupContentView: View {
    let backup: BackupInfo

    @State private var restoreError: String?
    @State private var missingSources: [String] = []
    @State private var showRestoreAlert = false
    @State private var showRestoreErrorAlert = false
    @State private var showMissingSourcesAlert = false
    @State private var mergeRestoreMode = true

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlatformNavigationStack {
            List {
                Section {
                    infoCell(title: NSLocalizedString("NAME"), value: backup.name ?? NSLocalizedString("NONE"))
                    infoCell(
                        title: NSLocalizedString("DATE"),
                        value: backup.date.formatted(date: .numeric, time: .shortened)
                    )
                    if backup.isLightweightV2 {
                        infoCell(title: "格式", value: "轻量索引备份 v2")
                    }
                }
                Section {
                    infoCell(
                        title: NSLocalizedString("LIBRARY_ENTRIES"),
                        value: String(backup.counts.library)
                    )
                    infoCell(
                        title: NSLocalizedString("HISTORY"),
                        value: String(backup.counts.history)
                    )
                    infoCell(
                        title: NSLocalizedString("SOURCES"),
                        value: String(backup.counts.sources)
                    )
                    if backup.embeddedSourcePackageCount > 0 {
                        infoCell(
                            title: "内嵌漫画源包",
                            value: String(backup.embeddedSourcePackageCount)
                        )
                    }
                    infoCell(
                        title: NSLocalizedString("TRACKING"),
                        value: String(backup.counts.trackItems)
                    )
                    infoCell(
                        title: NSLocalizedString("CATEGORIES"),
                        value: String(backup.counts.categories)
                    )
                    infoCell(
                        title: NSLocalizedString("VOCABULARY"),
                        value: String(backup.counts.vocabulary)
                    )
                    infoCell(
                        title: NSLocalizedString("SETTINGS"),
                        value: String(backup.counts.settings)
                    )
                }

                if backup.isLightweightV2 {
                    Section {
                        LargeButton {
                            mergeRestoreMode = true
                            showRestoreAlert = true
                        } label: {
                            HStack {
                                Image(systemName: "arrow.triangle.merge")
                                Text("智能合并恢复（推荐）")
                            }
                        }

                        LargeButton {
                            mergeRestoreMode = false
                            showRestoreAlert = true
                        } label: {
                            HStack {
                                Image(systemName: "gearshape.arrow.trianglehead.2.clockwise.rotate.90")
                                Text("覆盖恢复")
                            }
                        }
                    } footer: {
                        Text("智能合并会保留现有书架与进度并与备份双向合并；覆盖恢复会用备份替换当前记录。恢复前均会自动生成回滚快照。")
                    }
                } else {
                    Section {
                        LargeButton {
                            mergeRestoreMode = false
                            showRestoreAlert = true
                        } label: {
                            HStack {
                                Image(systemName: "gearshape.arrow.trianglehead.2.clockwise.rotate.90")
                                Text(NSLocalizedString("RESTORE"))
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("BACKUP_INFO_TITLE"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .alert(NSLocalizedString("RESTORE_BACKUP"), isPresented: $showRestoreAlert) {
                Button(NSLocalizedString("CANCEL"), role: .cancel) {}
                Button(NSLocalizedString("RESTORE"), role: mergeRestoreMode ? .none : .destructive) {
                    restore(mergeExisting: mergeRestoreMode)
                }
            } message: {
                Text(mergeRestoreMode
                    ? "将与本机现有书架、阅读进度及漫画源合并，并自动保存恢复前快照。"
                    : NSLocalizedString("RESTORE_BACKUP_TEXT")
                )
            }
            .alert(NSLocalizedString("BACKUP_ERROR"), isPresented: $showRestoreErrorAlert) {
                Button(NSLocalizedString("OK"), role: .cancel) {}
            } message: {
                Text(String(format: NSLocalizedString("BACKUP_ERROR_TEXT"), restoreError ?? NSLocalizedString("UNKNOWN")))
            }
            .alert(NSLocalizedString("MISSING_SOURCES"), isPresented: $showMissingSourcesAlert) {
                Button(NSLocalizedString("OK"), role: .cancel) {}
            } message: {
                Text(NSLocalizedString("MISSING_SOURCES_TEXT") + missingSources.map { "\n- \($0)" }.joined())
            }
        }
    }

    func infoCell(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .lineLimit(1)
            Spacer()
            Text(value)
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
    }

    func restore(mergeExisting: Bool = true) {
        Task {
            // the backup contents are only decoded here, when they're actually needed
            let loaded = await BackupManager.shared.restore(from: backup.url, mergeExisting: mergeExisting)
            if !loaded {
                restoreError = NSLocalizedString("CORRUPTED_BACKUP")
                showRestoreErrorAlert = true
            } else {
                dismiss()
            }
        }
    }
}
