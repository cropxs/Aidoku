//
//  ReaderViewController+HorizontalScrub.swift
//  Aidoku
//
//  Horizontal swipe-to-scrub gesture linked with the reader progress slider.
//  Single-finger horizontal swipe in vertical/webtoon modes; two-finger horizontal swipe in LTR/RTL paged modes.
//

import UIKit

struct HorizontalScrubState {
    var startValue: CGFloat = 0
    var isActive = false
    var revealedBottomBarForScrub = false
    var hideWorkItem: DispatchWorkItem?
}

extension ReaderViewController {
    func configureHorizontalScrubGesture() {
        if let existing = horizontalScrubPanGesture {
            view.removeGestureRecognizer(existing)
        }
        if let existingTwoFinger = twoFingerHorizontalScrubPanGesture {
            view.removeGestureRecognizer(existingTwoFinger)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleHorizontalScrub(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
        horizontalScrubPanGesture = pan

        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleHorizontalScrub(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = self
        view.addGestureRecognizer(twoFingerPan)
        twoFingerHorizontalScrubPanGesture = twoFingerPan
    }

    func cancelHorizontalScrubAutoHide() {
        horizontalScrubState.hideWorkItem?.cancel()
        horizontalScrubState.hideWorkItem = nil
        horizontalScrubState.revealedBottomBarForScrub = false
    }

    private var supportsSingleFingerHorizontalScrub: Bool {
        if reader is ReaderWebtoonViewController || reader is ReaderTextViewController {
            return true
        }
        if reader is ReaderPagedViewController && readingMode == .vertical {
            return true
        }
        return false
    }

    private var supportsTwoFingerHorizontalScrub: Bool {
        if reader is ReaderPagedViewController && (readingMode == .ltr || readingMode == .rtl) {
            return true
        }
        if reader is ReaderPagedTextViewController {
            return true
        }
        return false
    }

    private var isReaderContentZoomed: Bool {
        if let webtoon = reader as? ReaderWebtoonViewController {
            return webtoon.scrollView.zoomScale > 1.01
        }
        if let paged = reader as? ReaderPagedViewController {
            return paged.isCurrentPageZoomed
        }
        return false
    }

    func shouldBeginHorizontalScrub(_ pan: UIPanGestureRecognizer) -> Bool {
        let isSingleFinger = pan === horizontalScrubPanGesture
        let isTwoFinger = pan === twoFingerHorizontalScrubPanGesture
        guard
            (isSingleFinger && supportsSingleFingerHorizontalScrub) || (isTwoFinger && supportsTwoFingerHorizontalScrub),
            !isSwitchingChapter,
            !isReaderContentZoomed,
            (toolbarView.totalPages ?? 0) > 1
        else {
            return false
        }

        let location = pan.location(in: view)
        // Leave the left edge free for navigation back swipe, and don't steal touches on the bottom bar itself.
        guard location.x > 24, location.x < view.bounds.width - 12 else {
            return false
        }
        if !bottomBar.isHidden, bottomBar.frame.contains(location) {
            return false
        }

        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.4 && abs(velocity.x) > 30
    }

    func shouldHorizontalScrubBeRequiredToFail(
        by otherGestureRecognizer: UIGestureRecognizer,
        gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let isSingle = gestureRecognizer === horizontalScrubPanGesture && supportsSingleFingerHorizontalScrub
        let isTwo = gestureRecognizer === twoFingerHorizontalScrubPanGesture
            && supportsTwoFingerHorizontalScrub
            && otherGestureRecognizer.numberOfTouches >= 2
        guard
            isSingle || isTwo,
            otherGestureRecognizer !== horizontalScrubPanGesture,
            otherGestureRecognizer !== twoFingerHorizontalScrubPanGesture,
            otherGestureRecognizer is UIPanGestureRecognizer
        else {
            return false
        }
        let typeName = String(describing: type(of: otherGestureRecognizer))
        if typeName.contains("ParallaxTransition") || typeName.contains("ContentSwipeDismiss") {
            return false
        }
        if let otherView = otherGestureRecognizer.view, otherView is UIScrollView {
            return true
        }
        return false
    }

    @objc private func handleHorizontalScrub(_ gesture: UIPanGestureRecognizer) {
        guard let totalPages = toolbarView.totalPages, totalPages > 1 else { return }

        switch gesture.state {
            case .began:
                cancelHorizontalScrubAutoHide()
                horizontalScrubState.isActive = true
                horizontalScrubState.startValue = toolbarView.sliderView.currentValue

                if let webtoon = reader as? ReaderWebtoonViewController {
                    webtoon.pauseAutoScroll()
                }

                // Reveal the bottom progress bar if bars were hidden so the user sees live linkage.
                if bottomBar.isHidden || bottomBar.alpha < 0.05 {
                    horizontalScrubState.revealedBottomBarForScrub = true
                    bottomBar.isHidden = false
                    sliderExtensionView.isHidden = false
                    UIView.animate(withDuration: 0.16, delay: 0, options: .beginFromCurrentState) {
                        self.bottomBar.alpha = 1
                        self.sliderExtensionView.alpha = 1
                    }
                } else {
                    horizontalScrubState.revealedBottomBarForScrub = false
                }

                updateScrubHud(totalPages: totalPages, progress: horizontalScrubState.startValue)
                scrubHudView.isHidden = false
                UIView.animate(withDuration: 0.14, delay: 0, options: .beginFromCurrentState) {
                    self.scrubHudView.alpha = 1
                }

            case .changed:
                guard horizontalScrubState.isActive else { return }
                let translationX = gesture.translation(in: view).x
                let span = max(view.bounds.width * 0.9, 280)
                let rawDelta = translationX / span
                let signedDelta = toolbarView.sliderView.direction == .backward ? -rawDelta : rawDelta
                let nextValue = min(max(horizontalScrubState.startValue + signedDelta, 0), 1)

                toolbarView.sliderView.currentValue = nextValue
                reader?.sliderMoved(value: nextValue)
                updateScrubHud(totalPages: totalPages, progress: nextValue)

            case .ended, .cancelled, .failed:
                guard horizontalScrubState.isActive else { return }
                horizontalScrubState.isActive = false

                let finalValue = toolbarView.sliderView.currentValue
                reader?.sliderStopped(value: finalValue)
                updateScrubHud(totalPages: totalPages, progress: finalValue)

                let shouldAutoHideBottomBar = horizontalScrubState.revealedBottomBarForScrub && statusBarHidden
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    UIView.animate(withDuration: 0.22, delay: 0, options: .beginFromCurrentState) {
                        self.scrubHudView.alpha = 0
                        if shouldAutoHideBottomBar && self.statusBarHidden {
                            self.bottomBar.alpha = 0
                            self.sliderExtensionView.alpha = 0
                        }
                    } completion: { _ in
                        self.scrubHudView.isHidden = true
                        if shouldAutoHideBottomBar && self.statusBarHidden {
                            self.bottomBar.isHidden = true
                            self.sliderExtensionView.isHidden = true
                        }
                        self.horizontalScrubState.revealedBottomBarForScrub = false
                    }
                }
                horizontalScrubState.hideWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem)

            default:
                break
        }
    }

    private func updateScrubHud(totalPages: Int, progress: CGFloat) {
        let estimatedPage = Int(round(progress * CGFloat(max(totalPages - 1, 0)))) + 1
        let displayPage = toolbarView.currentPageValue ?? estimatedPage
        scrubHudView.update(page: displayPage, totalPages: totalPages, progress: progress)
    }
}
