//
//  ReaderWebtoonViewController+LongScreenshot.swift
//  Aidoku
//
//  Tracks exact page + sub-page ratio boundaries while the user manually scrolls
//  to capture a webtoon/continuous long screenshot without overlap misalignment.
//

import AidokuRunner
import UIKit

struct WebtoonScreenshotAnchor: Comparable {
    let chapterKey: String
    let itemIndex: Int
    let fraction: CGFloat
    let sectionOrderSnapshot: Int

    static func < (lhs: WebtoonScreenshotAnchor, rhs: WebtoonScreenshotAnchor) -> Bool {
        if lhs.sectionOrderSnapshot != rhs.sectionOrderSnapshot {
            return lhs.sectionOrderSnapshot < rhs.sectionOrderSnapshot
        }
        if lhs.itemIndex != rhs.itemIndex {
            return lhs.itemIndex < rhs.itemIndex
        }
        return lhs.fraction < rhs.fraction
    }
}

struct WebtoonScreenshotCaptureSession {
    var startAnchor: WebtoonScreenshotAnchor
    var endAnchor: WebtoonScreenshotAnchor
}

extension ReaderWebtoonViewController {
    func startLongScreenshotCapture() {
        guard let initialSession = makeCurrentViewportCaptureSession() else { return }
        screenshotCaptureSession = initialSession
        notifyCaptureProgress()
    }

    func resetLongScreenshotCapture() {
        guard let resetSession = makeCurrentViewportCaptureSession() else { return }
        screenshotCaptureSession = resetSession
        notifyCaptureProgress()
    }

    func cancelLongScreenshotCapture() {
        screenshotCaptureSession = nil
    }

    func updateLongScreenshotCaptureOnScroll() {
        if screenshotCaptureSession == nil {
            startLongScreenshotCapture()
            return
        }
        guard var session = screenshotCaptureSession else { return }
        let topY = max(0, scrollView.contentOffset.y)
        let bottomY = max(topY + 1, scrollView.contentOffset.y + scrollView.bounds.height)

        if let topAnchor = resolveScreenshotAnchor(atY: topY, clampEnd: false), topAnchor < session.startAnchor {
            session.startAnchor = topAnchor
        }
        if let bottomAnchor = resolveScreenshotAnchor(atY: bottomY, clampEnd: true), bottomAnchor > session.endAnchor {
            session.endAnchor = bottomAnchor
        }
        screenshotCaptureSession = session
        notifyCaptureProgress()
    }

    func finishLongScreenshotCapture() -> [ReaderLongScreenshotSlice] {
        guard let session = screenshotCaptureSession else { return [] }
        defer { screenshotCaptureSession = nil }

        guard
            let startLoc = resolveIndexPath(for: session.startAnchor),
            let endLoc = resolveIndexPath(for: session.endAnchor)
        else { return [] }

        var slices: [ReaderLongScreenshotSlice] = []
        let startTuple = (startLoc.section, startLoc.item)
        let endTuple = (endLoc.section, endLoc.item)
        guard startTuple <= endTuple else { return [] }

        for section in startLoc.section...endLoc.section {
            guard chapters.indices.contains(section), pages.indices.contains(section) else { continue }
            let sectionChapter = chapters[section]
            let sectionPages = pages[section]
            let firstItem = section == startLoc.section ? startLoc.item : 0
            let lastItem = section == endLoc.section ? endLoc.item : sectionPages.count - 1
            guard firstItem <= lastItem else { continue }

            for item in firstItem...lastItem {
                guard sectionPages.indices.contains(item) else { continue }
                let page = sectionPages[item]
                let topFraction: CGFloat = (section == startLoc.section && item == startLoc.item)
                    ? session.startAnchor.fraction
                    : 0
                let bottomFraction: CGFloat = (section == endLoc.section && item == endLoc.item)
                    ? session.endAnchor.fraction
                    : 1
                guard bottomFraction - topFraction > 0.005 else { continue }

                switch page.type {
                    case .imagePage:
                        guard !page.isTextPage else { continue }
                        slices.append(
                            ReaderLongScreenshotSlice(
                                id: "\(sectionChapter.key)-\(page.key)",
                                content: .page(page),
                                topFraction: topFraction,
                                bottomFraction: bottomFraction
                            )
                        )
                    case .nextInfoPage:
                        let nextChapter = chapters[safe: section + 1] ?? delegate?.getNextChapter()
                        slices.append(
                            ReaderLongScreenshotSlice(
                                id: "transition-next-\(sectionChapter.key)",
                                content: .transition(
                                    upperLabel: NSLocalizedString("FINISHED_COLON"),
                                    upperTitle: sectionChapter.formattedTitle(),
                                    lowerLabel: NSLocalizedString("NEXT_COLON"),
                                    lowerTitle: nextChapter?.formattedTitle() ?? NSLocalizedString("NO_NEXT_CHAPTER")
                                ),
                                topFraction: topFraction,
                                bottomFraction: bottomFraction
                            )
                        )
                    case .prevInfoPage:
                        // Avoid duplicating if the previous section already ended with a nextInfoPage separator
                        let prevSectionAlreadyHasNextInfo = section > 0 && pages[section - 1].last?.type == .nextInfoPage
                        guard !prevSectionAlreadyHasNextInfo else { continue }
                        let prevChapter = chapters[safe: section - 1] ?? delegate?.getPreviousChapter()
                        slices.append(
                            ReaderLongScreenshotSlice(
                                id: "transition-prev-\(sectionChapter.key)",
                                content: .transition(
                                    upperLabel: NSLocalizedString("PREVIOUS_COLON"),
                                    upperTitle: prevChapter?.formattedTitle() ?? NSLocalizedString("NO_PREVIOUS_CHAPTER"),
                                    lowerLabel: NSLocalizedString("CURRENT_COLON"),
                                    lowerTitle: sectionChapter.formattedTitle()
                                ),
                                topFraction: topFraction,
                                bottomFraction: bottomFraction
                            )
                        )
                }
            }
        }
        return slices
    }

    private func makeCurrentViewportCaptureSession() -> WebtoonScreenshotCaptureSession? {
        let topY = max(0, scrollView.contentOffset.y)
        let bottomY = max(topY + 1, scrollView.contentOffset.y + scrollView.bounds.height)
        guard
            let start = resolveScreenshotAnchor(atY: topY, clampEnd: false),
            let end = resolveScreenshotAnchor(atY: bottomY, clampEnd: true)
        else { return nil }
        return WebtoonScreenshotCaptureSession(startAnchor: start, endAnchor: max(start, end))
    }

    private func resolveScreenshotAnchor(atY y: CGFloat, clampEnd: Bool) -> WebtoonScreenshotAnchor? {
        guard let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout else {
            return nil
        }

        var firstCandidate: (section: Int, item: Int, frame: CGRect)?
        var lastCandidate: (section: Int, item: Int, frame: CGRect)?

        for section in 0..<pages.count {
            for item in 0..<pages[section].count {
                let indexPath = IndexPath(item: item, section: section)
                guard let frame = layout.layoutAttributesForItem(at: indexPath)?.frame, frame.height > 0 else {
                    continue
                }
                if firstCandidate == nil {
                    firstCandidate = (section, item, frame)
                }
                lastCandidate = (section, item, frame)

                if y >= frame.minY && y <= frame.maxY {
                    let fraction = min(max((y - frame.minY) / frame.height, 0), 1)
                    return WebtoonScreenshotAnchor(
                        chapterKey: chapters[section].key,
                        itemIndex: item,
                        fraction: fraction,
                        sectionOrderSnapshot: section
                    )
                }
            }
        }

        if clampEnd, let last = lastCandidate, y >= last.frame.maxY {
            return WebtoonScreenshotAnchor(
                chapterKey: chapters[last.section].key,
                itemIndex: last.item,
                fraction: 1,
                sectionOrderSnapshot: last.section
            )
        }
        if !clampEnd, let first = firstCandidate, y <= first.frame.minY {
            return WebtoonScreenshotAnchor(
                chapterKey: chapters[first.section].key,
                itemIndex: first.item,
                fraction: 0,
                sectionOrderSnapshot: first.section
            )
        }
        return nil
    }

    private func resolveIndexPath(for anchor: WebtoonScreenshotAnchor) -> IndexPath? {
        guard let section = chapters.firstIndex(where: { $0.key == anchor.chapterKey }) else {
            return nil
        }
        guard pages.indices.contains(section), !pages[section].isEmpty else {
            return nil
        }
        let clampedItem = min(max(anchor.itemIndex, 0), pages[section].count - 1)
        return IndexPath(item: clampedItem, section: section)
    }

    private func notifyCaptureProgress() {
        guard
            let session = screenshotCaptureSession,
            let startLoc = resolveIndexPath(for: session.startAnchor),
            let endLoc = resolveIndexPath(for: session.endAnchor),
            let layout = collectionNode.collectionViewLayout as? VerticalContentOffsetPreservingLayout
        else { return }

        var imagePageCount = 0
        var estimatedHeightPoints: CGFloat = 0

        for section in startLoc.section...endLoc.section {
            guard pages.indices.contains(section) else { continue }
            let firstItem = section == startLoc.section ? startLoc.item : 0
            let lastItem = section == endLoc.section ? endLoc.item : pages[section].count - 1
            guard firstItem <= lastItem else { continue }

            for item in firstItem...lastItem {
                guard pages[section].indices.contains(item) else { continue }
                if pages[section][item].type == .imagePage {
                    imagePageCount += 1
                }
                if let frame = layout.layoutAttributesForItem(at: IndexPath(item: item, section: section))?.frame {
                    let topF = (section == startLoc.section && item == startLoc.item) ? session.startAnchor.fraction : 0
                    let botF = (section == endLoc.section && item == endLoc.item) ? session.endAnchor.fraction : 1
                    estimatedHeightPoints += frame.height * max(0, botF - topF)
                }
            }
        }

        let screenScale = view.window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let estimatedPixels = Int((estimatedHeightPoints * screenScale).rounded())
        onScreenshotCaptureProgress?(imagePageCount, estimatedPixels)
    }
}
