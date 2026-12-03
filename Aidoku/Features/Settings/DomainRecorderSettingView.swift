//
//  DomainRecorderSettingView.swift
//  Aidoku
//
//  Collapsible Settings widget to toggle domain/host recording, inspect
//  deduplicated hosts, and export proxy routing rules.
//

import SwiftUI
import UIKit

struct DomainRecorderSettingView: View {
    @State private var isExpanded = false
    @State private var isEnabled = DomainRecorder.shared.isEnabled
    @State private var entries: [RecordedDomainEntry] = DomainRecorder.shared.allEntries(sortedByHost: false)
    @State private var rootDomains: [String] = DomainRecorder.shared.rootDomains()
    @State private var showAllSheet = false
    @State private var showClearConfirm = false
    @State private var copiedBannerText: String?
    @State private var shareItem: DomainSharePayload?

    private var summarySubtitle: String {
        let stateText = isEnabled
            ? NSLocalizedString("DOMAIN_RECORDER_ON")
            : NSLocalizedString("DOMAIN_RECORDER_OFF")
        return String(
            format: NSLocalizedString("DOMAIN_RECORDER_STATUS_FORMAT"),
            stateText,
            entries.count
        )
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Toggle(
                NSLocalizedString("DOMAIN_RECORDER_ENABLE"),
                isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        isEnabled = newValue
                        DomainRecorder.shared.isEnabled = newValue
                    }
                )
            )

            Text(NSLocalizedString("DOMAIN_RECORDER_HINT"))
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Menu {
                    exportMenuItems
                } label: {
                    Label(NSLocalizedString("DOMAIN_RECORDER_EXPORT_ALL"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                }
                .disabled(entries.isEmpty)

                Spacer()

                Button {
                    showAllSheet = true
                } label: {
                    Text(String(format: NSLocalizedString("DOMAIN_RECORDER_VIEW_ALL_FORMAT"), entries.count))
                        .font(.subheadline)
                }
                .disabled(entries.isEmpty)

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Text(NSLocalizedString("CLEAR"))
                        .font(.subheadline)
                }
                .disabled(entries.isEmpty)
            }
            .buttonStyle(.borderless)

            if let copiedBannerText {
                Label(copiedBannerText, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(.green)
            }

            if entries.isEmpty {
                Text(NSLocalizedString("DOMAIN_RECORDER_EMPTY"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(entries.prefix(12)) { entry in
                    domainPreviewRow(entry)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "network")
                    .resizable()
                    .renderingMode(.template)
                    .foregroundStyle(.white)
                    .aspectRatio(contentMode: .fit)
                    .padding(5)
                    .frame(width: 29, height: 29)
                    .background(Color.teal)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5))
                    .scaleEffect(0.75)

                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("DOMAIN_RECORDER"))
                        .foregroundStyle(.primary)
                    Text(summarySubtitle)
                        .font(.caption)
                        .foregroundStyle(isEnabled ? .green : .secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DomainRecorder.notificationName)) { _ in
            reloadData()
        }
        .onAppear {
            DomainRecorder.shared.syncEnabledFromDefaults()
            reloadData()
        }
        .sheet(isPresented: $showAllSheet) {
            DomainRecorderDetailSheet()
        }
        .sheet(item: $shareItem) { payload in
            DomainShareSheet(items: payload.items)
        }
        .confirmationDialog(
            NSLocalizedString("DOMAIN_RECORDER_CLEAR_CONFIRM_TITLE"),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("CLEAR"), role: .destructive) {
                DomainRecorder.shared.clearAll()
            }
            Button(NSLocalizedString("CANCEL"), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("DOMAIN_RECORDER_CLEAR_CONFIRM_MESSAGE"))
        }
    }

    @ViewBuilder
    private var exportMenuItems: some View {
        Section(NSLocalizedString("DOMAIN_EXPORT_SECTION_COPY")) {
            Button {
                copyFormatted(.plainHosts, itemCount: entries.count)
            } label: {
                Label(NSLocalizedString("DOMAIN_COPY_PLAIN"), systemImage: "doc.on.doc")
            }
            Button {
                copyFormatted(.clashDomain, itemCount: entries.count)
            } label: {
                Label(NSLocalizedString("DOMAIN_COPY_CLASH_DOMAIN"), systemImage: "doc.on.doc")
            }
            Button {
                copyFormatted(.clashSuffix, itemCount: rootDomains.count)
            } label: {
                Label(NSLocalizedString("DOMAIN_COPY_CLASH_SUFFIX"), systemImage: "doc.on.doc")
            }
            Button {
                copyFormatted(.ruleListSuffix, itemCount: rootDomains.count)
            } label: {
                Label(NSLocalizedString("DOMAIN_COPY_LIST_SUFFIX"), systemImage: "doc.on.doc")
            }
        }

        Section(NSLocalizedString("DOMAIN_EXPORT_SECTION_FILE")) {
            ForEach(DomainExportFormat.allCases) { format in
                Button {
                    exportFile(format)
                } label: {
                    Label(format.title, systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private func domainPreviewRow(_ entry: RecordedDomainEntry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.host)
                    .font(.system(.subheadline, design: .monospaced))
                    .lineLimit(1)
                Text(
                    String(
                        format: NSLocalizedString("DOMAIN_HIT_COUNT_FORMAT"),
                        entry.hitCount,
                        DomainRecorder.extractRootDomain(from: entry.host)
                    )
                )
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            }

            Spacer()

            Button {
                UIPasteboard.general.string = entry.host
                showCopiedFeedback(String(format: NSLocalizedString("DOMAIN_COPIED_SINGLE_FORMAT"), entry.host))
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                DomainRecorder.shared.removeHost(entry.host)
            } label: {
                Label(NSLocalizedString("DELETE"), systemImage: "trash")
            }
        }
    }

    private func reloadData() {
        isEnabled = DomainRecorder.shared.isEnabled
        entries = DomainRecorder.shared.allEntries(sortedByHost: false)
        rootDomains = DomainRecorder.shared.rootDomains()
    }

    private func copyFormatted(_ format: DomainExportFormat, itemCount: Int) {
        let text = DomainRecorder.shared.exportText(format: format)
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        showCopiedFeedback(String(format: NSLocalizedString("DOMAIN_COPIED_COUNT_FORMAT"), itemCount))
    }

    private func exportFile(_ format: DomainExportFormat) {
        if let url = DomainRecorder.shared.exportFile(format: format) {
            shareItem = DomainSharePayload(items: [url])
        }
    }

    private func showCopiedFeedback(_ message: String) {
        copiedBannerText = message
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if copiedBannerText == message {
                copiedBannerText = nil
            }
        }
    }
}

private struct DomainRecorderDetailSheet: View {
    enum DisplayMode: Int, CaseIterable, Identifiable {
        case exactHosts
        case rootDomains

        var id: Int { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [RecordedDomainEntry] = DomainRecorder.shared.allEntries(sortedByHost: true)
    @State private var rootDomains: [String] = DomainRecorder.shared.rootDomains()
    @State private var searchText = ""
    @State private var displayMode: DisplayMode = .exactHosts
    @State private var sortByHost = true
    @State private var showClearConfirm = false
    @State private var copiedText: String?
    @State private var shareItem: DomainSharePayload?

    private var filteredEntries: [RecordedDomainEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.host.contains(query) }
    }

    private var filteredRoots: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return rootDomains }
        return rootDomains.filter { $0.contains(query) }
    }

    var body: some View {
        PlatformNavigationStack {
            List {
                Section {
                    Picker(NSLocalizedString("DISPLAY_MODE"), selection: $displayMode) {
                        Text(String(format: NSLocalizedString("DOMAIN_TAB_EXACT_FORMAT"), entries.count))
                            .tag(DisplayMode.exactHosts)
                        Text(String(format: NSLocalizedString("DOMAIN_TAB_ROOT_FORMAT"), rootDomains.count))
                            .tag(DisplayMode.rootDomains)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                if let copiedText {
                    Section {
                        Label(copiedText, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.green)
                    }
                }

                if displayMode == .exactHosts {
                    Section {
                        ForEach(filteredEntries) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.host)
                                        .font(.system(.subheadline, design: .monospaced))
                                    Text(
                                        String(
                                            format: NSLocalizedString("DOMAIN_HIT_COUNT_FORMAT"),
                                            entry.hitCount,
                                            DomainRecorder.extractRootDomain(from: entry.host)
                                        )
                                    )
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIPasteboard.general.string = entry.host
                                showCopied(String(format: NSLocalizedString("DOMAIN_COPIED_SINGLE_FORMAT"), entry.host))
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    DomainRecorder.shared.removeHost(entry.host)
                                } label: {
                                    Label(NSLocalizedString("DELETE"), systemImage: "trash")
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        ForEach(filteredRoots, id: \.self) { root in
                            HStack {
                                Text(root)
                                    .font(.system(.subheadline, design: .monospaced))
                                Spacer()
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIPasteboard.general.string = root
                                showCopied(String(format: NSLocalizedString("DOMAIN_COPIED_SINGLE_FORMAT"), root))
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText)
            .navigationTitle(NSLocalizedString("DOMAIN_RECORDER"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("DONE")) {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if displayMode == .exactHosts {
                        Button {
                            sortByHost.toggle()
                            reload()
                        } label: {
                            Image(systemName: sortByHost ? "textformat.abc" : "clock")
                        }
                    }
                    Menu {
                        Button {
                            let text = DomainRecorder.shared.exportText(format: .plainHosts)
                            UIPasteboard.general.string = text
                            showCopied(String(format: NSLocalizedString("DOMAIN_COPIED_COUNT_FORMAT"), entries.count))
                        } label: {
                            Label(NSLocalizedString("DOMAIN_COPY_PLAIN"), systemImage: "doc.on.doc")
                        }
                        Button {
                            let text = DomainRecorder.shared.exportText(format: .clashSuffix)
                            UIPasteboard.general.string = text
                            showCopied(String(format: NSLocalizedString("DOMAIN_COPIED_COUNT_FORMAT"), rootDomains.count))
                        } label: {
                            Label(NSLocalizedString("DOMAIN_COPY_CLASH_SUFFIX"), systemImage: "doc.on.doc")
                        }
                        Divider()
                        ForEach(DomainExportFormat.allCases) { format in
                            Button {
                                if let url = DomainRecorder.shared.exportFile(format: format) {
                                    shareItem = DomainSharePayload(items: [url])
                                }
                            } label: {
                                Label(format.title, systemImage: "square.and.arrow.up")
                            }
                        }
                        Divider()
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label(NSLocalizedString("CLEAR"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(entries.isEmpty)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: DomainRecorder.notificationName)) { _ in
                reload()
            }
            .sheet(item: $shareItem) { payload in
                DomainShareSheet(items: payload.items)
            }
            .confirmationDialog(
                NSLocalizedString("DOMAIN_RECORDER_CLEAR_CONFIRM_TITLE"),
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button(NSLocalizedString("CLEAR"), role: .destructive) {
                    DomainRecorder.shared.clearAll()
                }
                Button(NSLocalizedString("CANCEL"), role: .cancel) {}
            } message: {
                Text(NSLocalizedString("DOMAIN_RECORDER_CLEAR_CONFIRM_MESSAGE"))
            }
        }
    }

    private func reload() {
        entries = DomainRecorder.shared.allEntries(sortedByHost: sortByHost)
        rootDomains = DomainRecorder.shared.rootDomains()
    }

    private func showCopied(_ message: String) {
        copiedText = message
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if copiedText == message {
                copiedText = nil
            }
        }
    }
}

private struct DomainSharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

private struct DomainShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
