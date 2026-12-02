//
//  ReaderLongScreenshotView.swift
//  Aidoku
//
//  SwiftUI sheet for selecting up to 5 pages, stitching an exact pixel-aligned
//  long screenshot, previewing it, and saving to Photos or sharing.
//

import AidokuRunner
import Photos
import SwiftUI
import UIKit

struct ReaderLongScreenshotView: View {
    let pages: [Page]
    let initialStartPage: Int
    let source: AidokuRunner.Source?
    let temporaryPageStore: ReaderTemporaryPageStore
    let readerBackgroundColor: UIColor

    @Environment(\.dismiss) private var dismiss

    @State private var startPage: Int
    @State private var endPage: Int
    @State private var quality: ReaderLongScreenshotQuality = .high
    @State private var includePageSpacing = false
    @State private var cropBorders = UserDefaults.standard.bool(forKey: "Reader.cropBorders")

    @State private var isGenerating = false
    @State private var loadedCount = 0
    @State private var totalToLoad = 0
    @State private var stitchedImage: UIImage?
    @State private var errorMessage: String?

    @State private var isSavingToPhotos = false
    @State private var savedToPhotos = false
    @State private var showPhotosDeniedAlert = false
    @State private var showShareSheet = false

    private var totalPages: Int {
        pages.count
    }

    init(
        pages: [Page],
        initialPage: Int,
        source: AidokuRunner.Source?,
        temporaryPageStore: ReaderTemporaryPageStore,
        readerBackgroundColor: UIColor
    ) {
        self.pages = pages
        self.source = source
        self.temporaryPageStore = temporaryPageStore
        self.readerBackgroundColor = readerBackgroundColor

        let clampedStart = max(1, min(initialPage, max(pages.count, 1)))
        let clampedEnd = min(max(pages.count, 1), clampedStart + ReaderLongScreenshotService.maxPageCount - 1)
        self.initialStartPage = clampedStart
        _startPage = State(initialValue: clampedStart)
        _endPage = State(initialValue: clampedEnd)
    }

    var body: some View {
        PlatformNavigationStack {
            VStack(spacing: 0) {
                if let stitchedImage {
                    previewSection(image: stitchedImage)
                } else {
                    configForm
                }
            }
            .navigationTitle(NSLocalizedString("LONG_SCREENSHOT"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("DONE")) {
                        dismiss()
                    }
                }
                if stitchedImage != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(NSLocalizedString("LONG_SCREENSHOT_RESELECT")) {
                            withAnimation {
                                stitchedImage = nil
                                savedToPhotos = false
                                errorMessage = nil
                            }
                        }
                    }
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
                if let stitchedImage {
                    ActivityShareSheet(items: [stitchedImage])
                }
            }
        }
    }

    private var configForm: some View {
        List {
            Section {
                HStack {
                    Text(NSLocalizedString("LONG_SCREENSHOT_START_PAGE"))
                    Spacer()
                    Stepper(
                        String(format: NSLocalizedString("LONG_SCREENSHOT_PAGE_INDEX_FORMAT"), startPage),
                        value: Binding(
                            get: { startPage },
                            set: { updateStartPage($0) }
                        ),
                        in: 1...max(totalPages, 1)
                    )
                    .fixedSize()
                }

                HStack {
                    Text(NSLocalizedString("LONG_SCREENSHOT_END_PAGE"))
                    Spacer()
                    Stepper(
                        String(format: NSLocalizedString("LONG_SCREENSHOT_PAGE_INDEX_FORMAT"), endPage),
                        value: Binding(
                            get: { endPage },
                            set: { updateEndPage($0) }
                        ),
                        in: startPage...min(totalPages, startPage + ReaderLongScreenshotService.maxPageCount - 1)
                    )
                    .fixedSize()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        quickRangeButton(count: 1, label: NSLocalizedString("LONG_SCREENSHOT_CURRENT_ONLY"))
                        quickRangeButton(count: 3, label: String(format: NSLocalizedString("LONG_SCREENSHOT_PAGES_COUNT_FORMAT"), 3))
                        quickRangeButton(count: 5, label: String(format: NSLocalizedString("LONG_SCREENSHOT_PAGES_COUNT_FORMAT"), 5))
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(NSLocalizedString("LONG_SCREENSHOT_RANGE_HEADER"))
            } footer: {
                Text(
                    String(
                        format: NSLocalizedString("LONG_SCREENSHOT_RANGE_FOOTER_FORMAT"),
                        startPage,
                        endPage,
                        endPage - startPage + 1,
                        ReaderLongScreenshotService.maxPageCount
                    )
                )
            }

            Section(NSLocalizedString("LONG_SCREENSHOT_OPTIONS_HEADER")) {
                Picker(NSLocalizedString("LONG_SCREENSHOT_QUALITY"), selection: $quality) {
                    ForEach(ReaderLongScreenshotQuality.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                Toggle(NSLocalizedString("LONG_SCREENSHOT_KEEP_SPACING"), isOn: $includePageSpacing)
                Toggle(NSLocalizedString("CROP_BORDERS"), isOn: $cropBorders)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.red)
                        .font(.subheadline)
                }
            }

            Section {
                Button {
                    Task { await generateScreenshot() }
                } label: {
                    HStack {
                        Spacer()
                        if isGenerating {
                            ProgressView()
                                .padding(.trailing, 6)
                            Text(
                                String(
                                    format: NSLocalizedString("LONG_SCREENSHOT_PROGRESS_FORMAT"),
                                    loadedCount,
                                    max(totalToLoad, 1)
                                )
                            )
                        } else {
                            Label(NSLocalizedString("LONG_SCREENSHOT_GENERATE"), systemImage: "camera.viewfinder")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(isGenerating || totalPages == 0)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func previewSection(image: UIImage) -> some View {
        VStack(spacing: 0) {
            ScrollView([.vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: readerBackgroundColor))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
            }

            Divider()

            VStack(spacing: 10) {
                Text(
                    String(
                        format: NSLocalizedString("LONG_SCREENSHOT_RESULT_INFO_FORMAT"),
                        startPage,
                        endPage,
                        Int(image.size.width * image.scale),
                        Int(image.size.height * image.scale)
                    )
                )
                .font(.caption)
                .foregroundColor(.secondary)

                HStack(spacing: 12) {
                    Button {
                        Task { await saveToPhotoLibrary(image) }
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

    private func quickRangeButton(count: Int, label: String) -> some View {
        let targetEnd = min(totalPages, startPage + count - 1)
        let isSelected = endPage == targetEnd
        return Button(label) {
            endPage = targetEnd
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color(uiColor: .secondarySystemFill))
        .foregroundColor(isSelected ? .accentColor : .primary)
        .clipShape(Capsule())
    }

    private func updateStartPage(_ newValue: Int) {
        let clamped = max(1, min(newValue, max(totalPages, 1)))
        startPage = clamped
        if endPage < clamped {
            endPage = clamped
        } else if endPage - clamped + 1 > ReaderLongScreenshotService.maxPageCount {
            endPage = min(totalPages, clamped + ReaderLongScreenshotService.maxPageCount - 1)
        }
    }

    private func updateEndPage(_ newValue: Int) {
        let maxAllowed = min(totalPages, startPage + ReaderLongScreenshotService.maxPageCount - 1)
        endPage = max(startPage, min(newValue, maxAllowed))
    }

    private func generateScreenshot() async {
        isGenerating = true
        errorMessage = nil
        savedToPhotos = false
        let total = max(1, endPage - startPage + 1)
        loadedCount = 0
        totalToLoad = total
        defer { isGenerating = false }

        do {
            let result = try await ReaderLongScreenshotService.generateLongScreenshot(
                pages: pages,
                range: startPage...endPage,
                source: source,
                temporaryPageStore: temporaryPageStore,
                quality: quality,
                cropBorders: cropBorders,
                pageSpacing: includePageSpacing ? 12 : 0,
                backgroundColor: readerBackgroundColor
            ) { done, count in
                loadedCount = done
                totalToLoad = count
            }
            withAnimation {
                stitchedImage = result
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveToPhotoLibrary(_ image: UIImage) async {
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
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            savedToPhotos = true
        } catch {
            errorMessage = error.localizedDescription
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
