//
//  BackupsView.swift
//  Aidoku
//
//  Created by Skitty on 9/19/25.
//

import SwiftUI

struct BackupsView: View {
    @ObservedObject private var sync = GitHubSyncManager.shared

    @State private var backupUrls: [URL] = []
    @State private var backups: [URL: BackupInfo] = [:]
    @State private var invalidBackups: Set<URL> = []

    @State private var loadedInitialBackupInfo = false
    @State private var targetRestoreBackup: BackupInfo?
    @State private var targetExportBackup: BackupInfo?
    @State private var showCreateSheet = false
    @State private var showImportSheet = false
    @State private var showAutoBackupsSheet = false
    @State private var showImportFailAlert = false
    @State private var showTokenSheet = false
    @State private var showIndexSheet = false
    @State private var showRestoreSnapshotAlert = false
    @State private var showSyncReportAlert = false
    @State private var syncToastMessage: String?

    @State private var indexStats: (mangaCount: Int, duplicateGroupCount: Int, withHistoryCount: Int) = (0, 0, 0)

    @EnvironmentObject private var path: NavigationCoordinator

    @Namespace private var transitionNamespace

    private enum SheetID: String {
        case autoBackup
    }

    private static let syncTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    init() {
        self._backupUrls = State(initialValue: BackupManager.backupUrls)
    }

    private var syncStatusSubtitle: String {
        if let err = sync.lastError {
            return "同步异常：\(err)"
        }
        if sync.isSyncing {
            return "正在检查云端版本并合并…"
        }
        if let at = sync.lastSyncAt {
            let head = "上次同步 \(Self.syncTimeFormatter.string(from: at))"
            return sync.lastSummary.isEmpty ? head : "\(head) · \(sync.lastSummary)"
        }
        return sync.hasToken
            ? "打开 App 与书架/进度/设置变动时自动同步"
            : "请先绑定 GitHub Personal Token（仅需 gist 权限）"
    }

    var body: some View {
        let list = List {
            githubSyncSection
            libraryIndexSection
            Section {
                ForEach(backupUrls, id: \.self) { url in
                    let backup = backups[url]

                    if let backup {
                        backupCell(backup: backup)
                    } else if invalidBackups.contains(url) {
                        Text(NSLocalizedString("CORRUPTED_BACKUP"))
                    } else {
                        ProgressView()
                            .progressViewStyle(.circular)
                    }
                }
                .onDelete(perform: onDelete)
            } header: {
                Text("本地轻量备份")
            } footer: {
                Text("仅备份书架索引、阅读进度、设置与漫画源（绝不备份封面、图片缓存或下载章节）。")
            }
        }
        .animation(.default, value: backupUrls)
        .animation(.default, value: backups)
        .navigationTitle(NSLocalizedString("BACKUPS"))
        .sheet(isPresented: $showCreateSheet) {
            BackupCreateView()
        }
        .sheet(isPresented: $showTokenSheet) {
            GitHubSyncTokenSheet()
        }
        .sheet(isPresented: $showIndexSheet) {
            LibraryIndexDetailView()
        }
        .sheet(isPresented: $showImportSheet) {
            DocumentPickerView(
                allowedContentTypes: [
                    .init(filenameExtension: "aib")!,
                    .json
                ],
                onDocumentsPicked: { urls in
                    guard let url = urls.first else {
                        return
                    }
                    Task {
                        let result = await BackupManager.shared.importBackup(from: url)
                        if !result {
                            showImportFailAlert = true
                        }
                    }
                }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showAutoBackupsSheet) {
            AutomaticBackupsView()
                .navigationTransitionZoom(sourceID: SheetID.autoBackup, in: transitionNamespace)
        }
        .sheet(item: $targetRestoreBackup) { backup in
            BackupContentView(backup: backup)
        }
        .alert(NSLocalizedString("IMPORT_FAIL"), isPresented: $showImportFailAlert) {
            Button(NSLocalizedString("OK"), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("BACKUP_IMPORT_FAIL_TEXT"))
        }
        .alert("恢复同步前本地快照？", isPresented: $showRestoreSnapshotAlert) {
            Button(NSLocalizedString("CANCEL"), role: .cancel) {}
            Button("立即恢复", role: .destructive) {
                Task {
                    if await sync.restorePreSyncSnapshot() {
                        syncToastMessage = "已恢复同步前本地快照"
                        await reloadIndexStats()
                    }
                }
            }
        } message: {
            Text("将本机书架、阅读进度与设置回滚到上次云端合并前的状态。")
        }
        .alert("同步状态", isPresented: Binding(
            get: { syncToastMessage != nil },
            set: { if !$0 { syncToastMessage = nil } }
        )) {
            Button(NSLocalizedString("OK"), role: .cancel) {}
        } message: {
            Text(syncToastMessage ?? "")
        }
        .alert("上次同步明细", isPresented: $showSyncReportAlert) {
            Button(NSLocalizedString("OK"), role: .cancel) {}
        } message: {
            if let report = sync.lastReport {
                let bytesStr = ByteCountFormatter.string(fromByteCount: Int64(report.payloadBytes), countStyle: .file)
                Text(
                    """
                    结果：\(report.outcome)
                    书架漫画：\(report.libraryCount) 部
                    阅读进度：\(report.historyCount) 条
                    分类：\(report.categoriesCount) 个 · 漫画源：\(report.sourcesCount) 个
                    设置项：\(report.settingsCount) 项 · 同步体积：\(bytesStr)
                    源包变更：上传 \(report.sourcesUploaded) 个 / 安装 \(report.sourcesInstalled) 个
                    """
                )
            }
        }
        .onAppear {
            sync.syncOnBackupsEnter()
            Task { await reloadIndexStats() }
            guard !loadedInitialBackupInfo else { return }
            loadedInitialBackupInfo = true
            loadBackupInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: .updateBackupList)) { _ in
            backupUrls = BackupManager.backupUrls
            loadBackupInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: .updateLibrary)) { _ in
            Task { await reloadIndexStats() }
        }

        if #available(iOS 26.0, *) {
            list
                .toolbar {
                    toolbarContentiOS26
                }
        } else {
            list
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        autoBackupButton
                        createBackupButton
                    }
                }
        }
    }

    var autoBackupButton: some View {
        Button {
            showAutoBackupsSheet = true
        } label: {
            let imageName = if #available(iOS 18.0, *) {
                "clock.arrow.trianglehead.counterclockwise.rotate.90"
            } else {
                "clock.arrow.circlepath"
            }
            Image(systemName: imageName)
        }
        .matchedTransitionSourcePlease(id: SheetID.autoBackup, in: transitionNamespace)
    }

    var createBackupButton: some View {
        Menu {
            Button {
                showCreateSheet = true
            } label: {
                Label(NSLocalizedString("CREATE_BACKUP"), systemImage: "plus")
            }
            Button {
                showImportSheet = true
            } label: {
                Label(NSLocalizedString("IMPORT_BACKUP"), systemImage: "square.and.arrow.down")
            }
        } label: {
            Image(systemName: "plus")
        }
    }

    @available(iOS 26.0, *)
    @ToolbarContentBuilder
    var toolbarContentiOS26: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            autoBackupButton
        }

        ToolbarSpacer(placement: .topBarTrailing)

        ToolbarItem(placement: .topBarTrailing) {
            createBackupButton
        }
    }

    func backupCell(backup: BackupInfo) -> some View {
        let url = backup.url
        return Button {
            targetRestoreBackup = backup
        } label: {
            HStack {
                let date = DateFormatter.localizedString(from: backup.date, dateStyle: .short, timeStyle: .short)
                if let name = backup.name {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(name)
                                .lineLimit(1)
                            if backup.automatic {
                                automaticBadge
                            }
                        }
                        Text(date)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack {
                        Text(String(format: NSLocalizedString("BACKUP_%@"), date))
                            .lineLimit(1)
                        if backup.automatic {
                            automaticBadge
                        }
                    }
                }
                Spacer()
                if let size = backup.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
            }
        }
        .foregroundStyle(.primary)
        .swipeActions {
            Button(role: .destructive) {
                onDelete(at: IndexSet(integer: backupUrls.firstIndex(of: url)!))
            } label: {
                Label(NSLocalizedString("DELETE"), systemImage: "trash")
            }
            Button {
                showRenamePrompt(targetRenameBackupUrl: url, initialName: backup.name)
            } label: {
                Label(NSLocalizedString("RENAME"), systemImage: "pencil")
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button {
                targetExportBackup = backup
            } label: {
                Label(NSLocalizedString("EXPORT"), systemImage: "square.and.arrow.up")
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onChange(of: targetExportBackup) { newValue in
                        if newValue == backup {
                            export(url: url, sourceRect: geo.frame(in: .global))
                            targetExportBackup = nil
                        }
                    }
            }
        )
    }

    var automaticBadge: some View {
        Text(NSLocalizedString("AUTO"))
            .lineLimit(1)
            .foregroundStyle(.primary)
            .font(.caption)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(.blue.opacity(0.3))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    func onDelete(at offsets: IndexSet) {
        for offset in offsets {
            let url = backupUrls[offset]
            Task {
                await BackupManager.shared.removeBackup(url: url)
            }
            backups.removeValue(forKey: url)
        }
        backupUrls.remove(atOffsets: offsets)
    }

    func showRenamePrompt(targetRenameBackupUrl: URL, initialName: String?) {
        var alertTextField: UITextField?
        UIApplication.shared.appDelegate?.presentAlert(
            title: NSLocalizedString("RENAME_BACKUP"),
            message: NSLocalizedString("RENAME_BACKUP_TEXT"),
            actions: [
                UIAlertAction(title: NSLocalizedString("CANCEL"), style: .cancel),
                UIAlertAction(title: NSLocalizedString("OK"), style: .default) { _ in
                    guard let text = alertTextField?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                    renameBackup(url: targetRenameBackupUrl, name: text)
                }
            ],
            textFieldHandlers: [
                { textField in
                    textField.placeholder = NSLocalizedString("BACKUP_NAME")
                    textField.text = initialName
                    textField.autocorrectionType = .no
                    textField.returnKeyType = .done
                    alertTextField = textField
                }
            ],
            textFieldDisablesLastActionWhenEmpty: true
        )
    }
}

extension BackupsView {
    func loadBackupInfo() {
        Task.detached { [backupUrls] in
            for backupUrl in backupUrls {
                let backup = BackupInfo.load(from: backupUrl)
                await MainActor.run {
                    if let backup {
                        self.backups[backupUrl] = backup
                        self.invalidBackups.remove(backupUrl)
                    } else {
                        self.invalidBackups.insert(backupUrl)
                    }
                }
            }
        }
    }

    func renameBackup(url: URL, name: String) {
        Task {
            // renaming requires re-encoding the backup, so it can fail even though the info loaded fine
            let renamed = await BackupManager.shared.renameBackup(url: url, name: name)
            if !renamed {
                UIApplication.shared.appDelegate?.presentAlert(
                    title: NSLocalizedString("CORRUPTED_BACKUP"),
                    message: NSLocalizedString("CORRUPTED_BACKUP_TEXT")
                )
            }
        }
    }

    func reloadIndexStats() async {
        indexStats = await LibraryIndexStore.shared.stats()
    }

    func export(url: URL, sourceRect: CGRect) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let sourceView = path.rootViewController?.view else { return }
        vc.popoverPresentationController?.sourceView = sourceView
        vc.popoverPresentationController?.sourceRect = sourceRect
        path.present(vc)
    }

    var githubSyncSection: some View {
        Section {
            Toggle(isOn: $sync.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开启 GitHub 云同步")
                    Text("自动双向合并书架、进度、漫画源与设置（不含封面/缓存）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                showTokenSheet = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("GitHub Token")
                        Text(sync.hasToken ? "已绑定 @\(sync.username)，经 zlib 压缩与 SHA-256 校验后存入私有 Gist" : "未绑定，点击设置 Personal Access Token")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(sync.hasToken ? "@\(sync.username)" : "未绑定")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                }
            }
            .foregroundStyle(.primary)

            if sync.hasToken {
                Button {
                    Task {
                        if !sync.enabled { sync.enabled = true }
                        await sync.syncNow()
                        await reloadIndexStats()
                        if let err = sync.lastError {
                            syncToastMessage = err
                        } else if !sync.lastSummary.isEmpty {
                            syncToastMessage = sync.lastSummary
                        }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sync.isSyncing ? "正在同步…" : "立即同步")
                            Text(syncStatusSubtitle)
                                .font(.caption)
                                .foregroundStyle(sync.lastError == nil ? Color.secondary : Color.red)
                        }
                        Spacer()
                        if sync.isSyncing {
                            ProgressView()
                        } else if sync.lastSyncBytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(sync.lastSyncBytes), countStyle: .file))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .disabled(sync.isSyncing)

                if sync.lastReport != nil {
                    Button {
                        showSyncReportAlert = true
                    } label: {
                        HStack {
                            Text("查看上次同步明细")
                            Spacer()
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("云端已缓存漫画源包")
                        Text("GitHub 已存在相同备份时自动跳过，避免重复上传耗时")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(sync.backedUpSourcesCount) 个")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Toggle(isOn: $sync.includeSensitiveSettings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同步敏感设置")
                        Text("包含图源登录状态、Cookie 与追踪器 Token（仅存于私有 Gist）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if sync.hasPreSyncSnapshot {
                Button {
                    showRestoreSnapshotAlert = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("恢复同步前本地快照")
                        Text("将本机书架与进度回滚到上次云端合并前")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("GitHub 云同步")
        }
    }

    var libraryIndexSection: some View {
        Section {
            Button {
                showIndexSheet = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("书架索引与查重记录")
                        Text("已索引 \(indexStats.mangaCount) 部漫画 · 含阅读记录 \(indexStats.withHistoryCount) 部")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if indexStats.duplicateGroupCount > 0 {
                        Text("同名 \(indexStats.duplicateGroupCount) 组")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                }
            }
            .foregroundStyle(.primary)
        } header: {
            Text("书架索引")
        }
    }
}
