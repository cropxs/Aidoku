//
//  ReaderLongScreenshotView.swift
//  Aidoku
//
//  Previews the stitched long screenshot(s) generated from manual scrolling/paging,
//  lets the user adjust quality/spacing/border crop, save all parts to Photos, or share.
//

import AidokuRunner
import Photos
import SwiftUI
import UIKit

struct ReaderLongScreenshotView: View {
    let slices: [ReaderLongScreenshotSlice]
    let source: AidokuRunner.Source?
    let temporaryPageStore: ReaderTemporaryPageStore
    let readerBackgroundColor: UIColor
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var quality: ReaderLongScreenshotQuality = .high
    @State private var includePageSpacing = false
    @State private var cropBorders = UserDefaults.standard.bool(forKey: "Reader.cropBorders")
    @State private var showOptions = false

    @State private var isGenerating = false
    @State private var loadedCount = 0
    @State private var totalToLoad = 0
    @State private var result: ReaderLongScreenshotResult?
    @State private var errorMessage: String?

    @State private var isSavingToPhotos = false
    @State private var savedToPhotos = false
    @State private var showPhotosDeniedAlert = false
    @State private var showShareSheet = false

    var body: some View {
        PlatformNavigationStack {
            VStack(spacing: 0) {
                if showOptions {
                    optionsPanel
                    Divider()
                }

                if isGenerating {
                    generatingState
                } else if let errorMessage {
                    errorState(message: errorMessage)
                } else if let result, !result.images.isEmpty {
                    previewSection(result: result)
                } else {
                    Color.clear
                }
            }
            .navigationTitle(NSLocalizedString("LONG_SCREENSHOT"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("DONE")) {
                        closeSheet()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation {
                            showOptions.toggle()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .disabled(isGenerating)
                }
            }
            .alert(NSLocalizedString("ENABLE_PERMISSION"), isPresented: $showPhotosDeniedAlert) {
                Button(NSLocalizedString("SETTINGS")) {
                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(settingsURL)
                    }
                }
                Button(NSLocalizedString("CANCEL"), role: .cancel) {}
            } message: {
                Text(NSLocalizedString("PHOTOS_ACCESS_DENIED_TEXT"))
            }
            .sheet(isPresented: $showShareSheet) {
                if let result, !result.images.isEmpty {
                    ActivityShareSheet(items: result.images)
                }
            }
            .task {
                if result == nil && !isGenerating {
                    await generateScreenshot()
                }
            }
            .onChange(of: quality) { _ in
                Task { await generateScreenshot() }
            }
            .onChange(of: includePageSpacing) { _ in
                Task { await generateScreenshot() }
            }
            .onChange(of: cropBorders) { _ in
                Task { await generateScreenshot() }
            }
        }
    }

    private var optionsPanel: some View {
        VStack(spacing: 10) {
            Picker(NSLocalizedString("LONG_SCREENSHOT_QUALITY"), selection: $quality) {
                ForEach(ReaderLongScreenshotQuality.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Toggle(NSLocalizedString("LONG_SCREENSHOT_KEEP_SPACING"), isOn: $includePageSpacing)
                .font(.subheadline)
            Toggle(NSLocalizedString("CROP_BORDERS"), isOn: $cropBorders)
                .font(.subheadline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var generatingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .scaleEffect(1.1)
            Text(
                String(
                    format: NSLocalizedString("LONG_SCREENSHOT_PROGRESS_FORMAT"),
                    loadedCount,
                    max(totalToLoad, 1)
                )
            )
            .font(.subheadline)
            .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36))
                .foregroundColor(.red)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button(NSLocalizedString("RETRY")) {
                Task { await generateScreenshot() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewSection(result: ReaderLongScreenshotResult) -> some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                LazyVStack(spacing: 16) {
                    ForEach(Array(result.images.enumerated()), id: \.offset) { idx, image in
                        VStack(alignment: .leading, spacing: 6) {
                            if result.images.count > 1 {
                                Text(
                                    String(
                                        format: NSLocalizedString("LONG_SCREENSHOT_PART_HEADER_FORMAT"),
                                        idx + 1,
                                        result.images.count
                                    )
                                )
                                .font(.caption.weight(.medium))
                                .foregroundColor(.secondary)
                            }
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .background(Color(uiColor: readerBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
                                )
                        }
                    }
                }
                .padding(12)
            }

            Divider()

            VStack(spacing: 10) {
                Text(summaryText(for: result))
                    .font(.caption)
                    .foregroundColor(.secondary)

                HStack(spacing: 12) {
                    Button {
                        Task { await saveToPhotoLibrary(result.images) }
                    } label: {
                        HStack {
                            Spacer()
                            if isSavingToPhotos {
                                ProgressView()
                            } else if savedToPhotos {
                                Label(NSLocalizedString("LONG_SCREENSHOT_SAVED"), systemImage: "checkmark.circle.fill")
                            } else {
                                Label(NSLocalizedString("SAVE_TO_PHOTOS"), systemImage: "square.and.arrow.down")
                            }
                            Spacer()
                        }
                        .frame(height: 40)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSavingToPhotos)

                    Button {
                        showShareSheet = true
                    } label: {
                        HStack {
                            Spacer()
                            Label(NSLocalizedString("SHARE"), systemImage: "square.and.arrow.up")
                            Spacer()
                        }
                        .frame(height: 40)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
    }

    private func summaryText(for result: ReaderLongScreenshotResult) -> String {
        let totalHeight = result.images.reduce(0) { $0 + Int($1.size.height * $1.scale) }
        let width = result.images.first.map { Int($0.size.width * $0.scale) } ?? 0
        if result.images.count > 1 {
            return String(
                format: NSLocalizedString("LONG_SCREENSHOT_MULTI_SUMMARY_FORMAT"),
                result.images.count,
                width,
                totalHeight
            )
        } else {
            return String(
                format: NSLocalizedString("LONG_SCREENSHOT_SINGLE_SUMMARY_FORMAT"),
                width,
                totalHeight
            )
        }
    }

    private func generateScreenshot() async {
        isGenerating = true
        errorMessage = nil
        savedToPhotos = false
        loadedCount = 0
        totalToLoad = max(slices.count, 1)
        defer { isGenerating = false }

        do {
            let textColor = UIColor.label
            let secondaryColor = UIColor.secondaryLabel
            let generated = try await ReaderLongScreenshotService.generateLongScreenshot(
                slices: slices,
                source: source,
                temporaryPageStore: temporaryPageStore,
                quality: quality,
                cropBorders: cropBorders,
                pageSpacing: includePageSpacing ? 12 : 0,
                backgroundColor: readerBackgroundColor,
                textColor: textColor,
                secondaryTextColor: secondaryColor
            ) { done, total in
                loadedCount = done
                totalToLoad = total
            }
            result = generated
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveToPhotoLibrary(_ images: [UIImage]) async {
        isSavingToPhotos = true
        defer { isSavingToPhotos = false }

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else {
            showPhotosDeniedAlert = true
            return
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                for image in images {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
            }
            savedToPhotos = true
            try? await Task.sleep(nanoseconds: 350_000_000)
            closeSheet()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func closeSheet() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
