//
//  ReaderViewController+HorizontalScrub.swift
//  Aidoku
//
//  Horizontal swipe-to-scrub gesture linked with the reader progress slider.
//  Supports 4 configurable modes to prevent accidental triggers while scrolling vertically.
//

import UIKit

struct HorizontalScrubState {
    var startValue: CGFloat = 0
    var lastValue: CGFloat = 0
    var anchorTranslationX: CGFloat = 0
    var isPendingActivation = false
    var isActive = false
    var revealedBottomBarForScrub = false
    var hideWorkItem: DispatchWorkItem?
    var hudAnimationToken = 0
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
        pan.cancelsTouchesInView = false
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

    func cancelHorizontalScrubAutoHide(hideHudIfIdle: Bool = true) {
        horizontalScrubState.hideWorkItem?.cancel()
        horizontalScrubState.hideWorkItem = nil
        horizontalScrubState.revealedBottomBarForScrub = false
        if hideHudIfIdle && !horizontalScrubState.isActive {
            dismissHorizontalScrubHud(animated: true)
        }
    }

    func dismissHorizontalScrubHud(animated: Bool = true) {
        horizontalScrubState.hideWorkItem?.cancel()
        horizontalScrubState.hideWorkItem = nil
        horizontalScrubState.hudAnimationToken += 1
        let token = horizontalScrubState.hudAnimationToken

        guard !scrubHudView.isHidden || scrubHudView.alpha > 0 else { return }

        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: .beginFromCurrentState) {
                self.scrubHudView.alpha = 0
            } completion: { _ in
                guard self.horizontalScrubState.hudAnimationToken == token, !self.horizontalScrubState.isActive else { return }
                self.scrubHudView.isHidden = true
            }
        } else {
            scrubHudView.layer.removeAllAnimations()
            scrubHudView.alpha = 0
            scrubHudView.isHidden = true
        }
    }

    func cancelHorizontalScrubForChapterSwitch() {
        let wasActive = horizontalScrubState.isActive
        let wasPending = horizontalScrubState.isPendingActivation
        horizontalScrubState.isPendingActivation = false
        horizontalScrubState.isActive = false
        horizontalScrubState.revealedBottomBarForScrub = false
        if wasActive || wasPending {
            setVerticalScrollEnabled(true)
        }
        dismissHorizontalScrubHud(animated: false)
    }

    private var horizontalScrubMode: ReaderSettings.HorizontalScrubMode {
        AppSettings.reader.horizontalScrubMode.get()
    }

    private var supportsSingleFingerHorizontalScrub: Bool {
        guard horizontalScrubMode != .twoFinger else { return false }
        if reader is ReaderWebtoonViewController || reader is ReaderTextViewController {
            return true
        }
        if reader is ReaderPagedViewController && readingMode == .vertical {
            return true
        }
        return false
    }

    private var supportsTwoFingerHorizontalScrub: Bool {
        if horizontalScrubMode == .twoFinger {
            return reader != nil
        }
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

    private var isReaderActivelyScrolling: Bool {
        if let webtoon = reader as? ReaderWebtoonViewController {
            return webtoon.isActivelyScrolling
        }
        if let text = reader as? ReaderTextViewController {
            return text.isActivelyScrolling
        }
        if let paged = reader as? ReaderPagedViewController {
            return paged.isActivelyTransitioning
        }
        return false
    }

    private func setVerticalScrollEnabled(_ enabled: Bool) {
        if let webtoon = reader as? ReaderWebtoonViewController {
            webtoon.setHorizontalScrubLocked(!enabled)
        } else if let text = reader as? ReaderTextViewController {
            text.setHorizontalScrubLocked(!enabled)
        }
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

        let mode = horizontalScrubMode
        if mode != .highThreshold && isReaderActivelyScrolling {
            return false
        }

        let location = pan.location(in: view)
        // Leave edges free for back-swipe and avoid stealing touches on the bottom bar itself.
        guard location.x > 24, location.x < view.bounds.width - 12 else {
            return false
        }
        if !bottomBar.isHidden, bottomBar.frame.contains(location) {
            return false
        }

        if isSingleFinger && mode == .lowerHalf {
            let height = view.bounds.height
            guard location.y >= height * 0.5 && location.y <= height * 0.90 else {
                return false
            }
        }

        let velocity = pan.velocity(in: view)
        let translation = pan.translation(in: view)
        if isSingleFinger {
            return abs(velocity.x) > abs(velocity.y) * 2.2
                && abs(velocity.x) > 140
                && abs(translation.y) <= 10
        } else {
            return abs(velocity.x) > abs(velocity.y) * 1.6 && abs(velocity.x) > 60
        }
    }

    func shouldHorizontalScrubBeRequiredToFail(
        by otherGestureRecognizer: UIGestureRecognizer,
        gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Never block single-finger vertical scrolling upfront; horizontal scrub self-cancels
        // or locks scroll only after crossing the horizontal displacement threshold.
        let isTwoFinger = gestureRecognizer === twoFingerHorizontalScrubPanGesture
            && supportsTwoFingerHorizontalScrub
            && otherGestureRecognizer.numberOfTouches >= 2
        guard
            isTwoFinger,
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

    func shouldHorizontalScrubRecognizeSimultaneously(
        _ gestureRecognizer: UIGestureRecognizer,
        with otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard
            gestureRecognizer === horizontalScrubPanGesture,
            supportsSingleFingerHorizontalScrub,
            otherGestureRecognizer is UIPanGestureRecognizer,
            let otherView = otherGestureRecognizer.view,
            otherView is UIScrollView
        else {
            return false
        }
        let typeName = String(describing: type(of: otherGestureRecognizer))
        if typeName.contains("ParallaxTransition") || typeName.contains("ContentSwipeDismiss") {
            return false
        }
        return true
    }

    @objc private func handleHorizontalScrub(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
            case .began:
                guard let totalPages = toolbarView.totalPages, totalPages > 1 else { return }
                let translation = gesture.translation(in: view)
                if gesture === horizontalScrubPanGesture && abs(translation.x) < 20 {
                    horizontalScrubState.isPendingActivation = true
                    horizontalScrubState.isActive = false
                    return
                }
                activateHorizontalScrub(
                    anchorTranslationX: translation.x,
                    totalPages: totalPages
                )

            case .changed:
                guard let totalPages = toolbarView.totalPages, totalPages > 1 else { return }
                let translation = gesture.translation(in: view)
                if horizontalScrubState.isPendingActivation {
                    if abs(translation.y) > 14 && abs(translation.y) * 1.8 >= abs(translation.x) {
                        horizontalScrubState.isPendingActivation = false
                        gesture.isEnabled = false
                        gesture.isEnabled = true
                        return
                    }
                    if abs(translation.x) >= 20 && abs(translation.x) > abs(translation.y) * 2.2 {
                        horizontalScrubState.isPendingActivation = false
                        activateHorizontalScrub(
                            anchorTranslationX: translation.x,
                            totalPages: totalPages
                        )
                    } else {
                        return
                    }
                }

                guard horizontalScrubState.isActive else { return }
                let translationX = translation.x - horizontalScrubState.anchorTranslationX
                let span = max(view.bounds.width * 0.9, 280)
                let speedMultiplier = AppSettings.reader.horizontalScrubSpeed.get().multiplier
                let rawDelta = (translationX / span) * speedMultiplier
                let signedDelta = toolbarView.sliderView.direction == .backward ? -rawDelta : rawDelta
                let nextValue = min(max(horizontalScrubState.startValue + signedDelta, 0), 1)

                horizontalScrubState.lastValue = nextValue
                toolbarView.sliderView.currentValue = nextValue
                reader?.sliderMoved(value: nextValue)
                updateScrubHud(totalPages: totalPages, progress: nextValue)

            case .ended, .cancelled, .failed:
                horizontalScrubState.isPendingActivation = false

                guard horizontalScrubState.isActive else {
                    setVerticalScrollEnabled(true)
                    if !scrubHudView.isHidden {
                        dismissHorizontalScrubHud(animated: true)
                    }
                    return
                }
                horizontalScrubState.isActive = false

                let finalValue = horizontalScrubState.lastValue
                if let totalPages = toolbarView.totalPages, totalPages > 1, !isSwitchingChapter {
                    toolbarView.sliderView.currentValue = finalValue
                    // Settle reader position BEFORE unlocking vertical scrolling so residual
                    // touch motion or deceleration never pulls the offset backward on release.
                    reader?.sliderStopped(value: finalValue)
                    setVerticalScrollEnabled(true)
                    updateScrubHud(totalPages: totalPages, progress: finalValue)
                } else {
                    setVerticalScrollEnabled(true)
                    dismissHorizontalScrubHud(animated: false)
                    return
                }

                let shouldAutoHideBottomBar = horizontalScrubState.revealedBottomBarForScrub && statusBarHidden
                horizontalScrubState.hideWorkItem?.cancel()
                horizontalScrubState.hudAnimationToken += 1
                let token = horizontalScrubState.hudAnimationToken
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self, self.horizontalScrubState.hudAnimationToken == token, !self.horizontalScrubState.isActive else { return }
                    UIView.animate(withDuration: 0.22, delay: 0, options: .beginFromCurrentState) {
                        self.scrubHudView.alpha = 0
                        if shouldAutoHideBottomBar && self.statusBarHidden {
                            self.bottomBar.alpha = 0
                            self.sliderExtensionView.alpha = 0
                        }
                    } completion: { _ in
                        guard self.horizontalScrubState.hudAnimationToken == token, !self.horizontalScrubState.isActive else { return }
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

    private func activateHorizontalScrub(anchorTranslationX: CGFloat, totalPages: Int) {
        cancelHorizontalScrubAutoHide(hideHudIfIdle: false)
        horizontalScrubState.hudAnimationToken += 1
        setVerticalScrollEnabled(false)

        horizontalScrubState.isActive = true
        horizontalScrubState.anchorTranslationX = anchorTranslationX
        horizontalScrubState.startValue = toolbarView.sliderView.currentValue
        horizontalScrubState.lastValue = horizontalScrubState.startValue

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
    }

    private func updateScrubHud(totalPages: Int, progress: CGFloat) {
        let estimatedPage = Int(round(progress * CGFloat(max(totalPages - 1, 0)))) + 1
        let displayPage = toolbarView.currentPageValue ?? estimatedPage
        scrubHudView.update(page: displayPage, totalPages: totalPages, progress: progress)
    }
}
