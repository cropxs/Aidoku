//
//  ReaderViewController+LongScreenshot.swift
//  Aidoku
//
//  Coordinates interactive manual scroll / page-flip long screenshot capture
//  and presents the preview/export sheet upon completion.
//

import AidokuRunner
import SwiftUI
import UIKit

struct PagedScreenshotCaptureState {
    var slices: [ReaderLongScreenshotSlice] = []
    var capturedKeys: Set<String> = []
}

extension ReaderViewController {
    func makeScreenshotCaptureBar() -> ReaderLongScreenshotCaptureBar {
        let bar = ReaderLongScreenshotCaptureBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        return bar
    }

    var isCapturingLongScreenshot: Bool {
        if let webtoon = reader as? ReaderWebtoonViewController, webtoon.isCapturingScreenshot {
            return true
        }
        return pagedScreenshotCaptureState != nil
    }

    func configureScreenshotCaptureBar() {
        screenshotCaptureBar.onReset = { [weak self] in
            self?.resetLongScreenshotCapture()
        }
        screenshotCaptureBar.onCancel = { [weak self] in
            self?.cancelLongScreenshotCapture()
        }
        screenshotCaptureBar.onFinish = { [weak self] in
            self?.finishLongScreenshotCapture()
        }
    }

    @objc func openLongScreenshot() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()

        guard
            !(reader is ReaderTextViewController),
            !(reader is ReaderPagedTextViewController),
            !pages.isEmpty,
            pages.contains(where: { $0.type == .imagePage && !$0.isTextPage })
        else {
            let alert = UIAlertController(
                title: NSLocalizedString("LONG_SCREENSHOT"),
                message: NSLocalizedString("LONG_SCREENSHOT_NO_IMAGE_PAGES"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK"), style: .cancel))
            present(alert, animated: true)
            return
        }

        beginLongScreenshotCapture()
    }

    func beginLongScreenshotCapture() {
        hideBars()

        if let webtoon = reader as? ReaderWebtoonViewController {
            pagedScreenshotCaptureState = nil
            webtoon.onScreenshotCaptureProgress = { [weak self] pageCount, estimatedHeightPx in
                self?.screenshotCaptureBar.updateStatus(
                    pageCount: pageCount,
                    estimatedHeightPixels: estimatedHeightPx
                )
            }
            webtoon.startLongScreenshotCapture()
        } else {
            pagedScreenshotCaptureState = PagedScreenshotCaptureState()
            recordPagedCapturePages(currentPage...currentPage)
        }

        setScreenshotCaptureBarVisible(true)
    }

    func recordPagedCapturePages(_ pageRange: ClosedRange<Int>) {
        guard var state = pagedScreenshotCaptureState else { return }
        for pageNum in pageRange {
            guard
                let page = pages[safe: pageNum - 1],
                page.type == .imagePage,
                !page.isTextPage
            else { continue }
            let uniqueKey = "\(chapter.key)::\(page.key)"
            if state.capturedKeys.insert(uniqueKey).inserted {
                state.slices.append(
                    ReaderLongScreenshotSlice(
                        id: uniqueKey,
                        content: .page(page),
                        topFraction: 0,
                        bottomFraction: 1
                    )
                )
            }
        }
        pagedScreenshotCaptureState = state
        screenshotCaptureBar.updateStatus(
            pageCount: state.slices.count,
            estimatedHeightPixels: state.slices.count * 2200
        )
    }

    private func resetLongScreenshotCapture() {
        if let webtoon = reader as? ReaderWebtoonViewController {
            webtoon.resetLongScreenshotCapture()
        } else if pagedScreenshotCaptureState != nil {
            pagedScreenshotCaptureState = PagedScreenshotCaptureState()
            recordPagedCapturePages(currentPage...currentPage)
        }
    }

    func cancelLongScreenshotCapture() {
        if let webtoon = reader as? ReaderWebtoonViewController {
            webtoon.cancelLongScreenshotCapture()
            webtoon.onScreenshotCaptureProgress = nil
        }
        pagedScreenshotCaptureState = nil
        setScreenshotCaptureBarVisible(false)
    }

    private func finishLongScreenshotCapture() {
        var capturedSlices: [ReaderLongScreenshotSlice] = []
        if let webtoon = reader as? ReaderWebtoonViewController {
            capturedSlices = webtoon.finishLongScreenshotCapture()
            webtoon.onScreenshotCaptureProgress = nil
        } else if let state = pagedScreenshotCaptureState {
            capturedSlices = state.slices
            pagedScreenshotCaptureState = nil
        }

        setScreenshotCaptureBarVisible(false)

        guard !capturedSlices.isEmpty else { return }

        let backgroundMode = UserDefaults.standard.string(forKey: "Reader.backgroundColor")
        let bgColor: UIColor = switch backgroundMode {
            case "system", "auto":
                .systemBackground
            case "white":
                .white
            default:
                .black
        }

        let controller = UIHostingController(
            rootView: ReaderLongScreenshotView(
                slices: capturedSlices,
                source: source,
                temporaryPageStore: temporaryPageStore,
                readerBackgroundColor: bgColor
            )
        )
        let onClose: () -> Void = { [weak controller] in
            controller?.dismiss(animated: true)
        }
        controller.rootView.onClose = onClose
        present(controller, animated: true)
    }

    private func setScreenshotCaptureBarVisible(_ visible: Bool) {
        if visible {
            view.bringSubviewToFront(screenshotCaptureBar)
            screenshotCaptureBar.alpha = 0
            screenshotCaptureBar.isHidden = false
            view.layoutIfNeeded()
            UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState) {
                self.screenshotCaptureBar.alpha = 1
            }
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState) {
                self.screenshotCaptureBar.alpha = 0
            } completion: { _ in
                self.screenshotCaptureBar.isHidden = true
            }
        }
    }
}
