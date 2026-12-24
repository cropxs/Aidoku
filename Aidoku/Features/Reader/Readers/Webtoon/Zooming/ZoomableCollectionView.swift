//
//  ZoomableCollectionView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/21/22.
//

import AsyncDisplayKit
import Gifu
import SwiftUI
import UIKit
import VisionKit

class ZoomableCollectionView: ASDisplayNode {
    let collectionNode: ASCollectionNode
    let scrollNode = ASScrollNode()
    let layout: UICollectionViewLayout
    private let dummyZoomView: UIView

    var onZoomScaleChanged: ((CGFloat) -> Void)?
    var doubleTapEnabled: Bool {
        get { zoomingTap.isEnabled }
        set { zoomingTap.isEnabled = newValue }
    }

    private lazy var zoomingTap: UITapGestureRecognizer = {
        let zoomingTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        zoomingTap.numberOfTapsRequired = 2
        return zoomingTap
    }()

    private struct TempGesture {
        weak var parent: UIView?
        let gesture: UIGestureRecognizer
    }

    private var tempGestures: [TempGesture] = []
    private var lastHit = Date.distantPast

    private var zoomDisplayLink: CADisplayLink?
    private var zoomAnimation: ZoomAnimationState?

    deinit {
        zoomDisplayLink?.invalidate()
    }

    @MainActor
    init(layout: UICollectionViewLayout) {
        self.layout = layout
        collectionNode = ASCollectionNode(collectionViewLayout: layout)
        dummyZoomView = UIView(frame: .zero)
        super.init()

        automaticallyManagesSubnodes = true
        collectionNode.backgroundColor = .clear

        if let layout = layout as? VerticalContentOffsetPreservingLayout {
            layout.onOffsetPreserved = { [weak self] offset in
                guard let self else { return }
                self.adjustContentSize()
                self.scrollNode.view.contentOffset = offset
            }
        }

        // remove gesture recognizers from the collection view (in order to use scroll view's)
//        collectionNode.view.gestureRecognizers?.forEach {
//            collectionNode.view.removeGestureRecognizer($0)
//        }

        scrollNode.view.delegate = self

        // bounce not supported since it doesn't call scrollViewDidZoom
        scrollNode.view.bouncesZoom = false
        scrollNode.view.addSubview(dummyZoomView)

        dummyZoomView.addGestureRecognizer(zoomingTap)
        dummyZoomView.isUserInteractionEnabled = true
    }

    override func layoutSpecThatFits(_ constrainedSize: ASSizeRange) -> ASLayoutSpec {
        ASOverlayLayoutSpec(child: collectionNode, overlay: scrollNode)
    }

    override func layoutDidFinish() {
        super.layoutDidFinish()
        Task { @MainActor in
            adjustContentSize()
        }
    }

    @MainActor
    func adjustContentSize() {
        let size = layout.collectionViewContentSize
        scrollNode.view.contentSize = size
        dummyZoomView.frame = CGRect(origin: .zero, size: size)
    }

    private var allowNextTouchPassThrough = false

    // move force touch gestures on cell nodes to scroll node and then remove on next hit
    // if the gestures aren't removed, new ones wont work
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let orig = collectionNode.hitTest(convert(point, to: collectionNode), with: event)
        if let orig {
            if allowNextTouchPassThrough {
                allowNextTouchPassThrough = false
                return orig
            }
            lazy var origType = String(describing: type(of: orig))
            if orig is DictionaryOverlayButton || orig is WebtoonPageRetryButton {
                return orig
            } else if orig is _ASDisplayView || orig is GIFImageView {
                if lastHit.timeIntervalSinceNow <= -0.1 {
                    if !tempGestures.isEmpty {
                        tempGestures.forEach {
                            scrollNode.view.removeGestureRecognizer($0.gesture)
                            $0.parent?.addGestureRecognizer($0.gesture)
                        }
                        tempGestures = []
                    }
                }
                lastHit = Date()

                orig.gestureRecognizers?.forEach {
                    if gestureRecognizerShouldBegin($0) {
                        tempGestures.append(TempGesture(parent: orig, gesture: $0))
                        orig.removeGestureRecognizer($0)
                        scrollNode.view.addGestureRecognizer($0)
                    }
                }
            } else if origType == "CGDrawingView" {
                allowNextTouchPassThrough = true
            } else if origType == "VKImageAnalysisButton" || origType == "VKCActionInfoButton" {
                return orig
            } else if origType == "VKCImageTextSelectionView_iOS" {
                // only allow text selection to avoid conflicting with zoom double tap gesture
                if let range = orig.value(forKey: "documentRange") as? UITextRange {
                    let selector = NSSelectorFromString("selectionRectsForRange:")
                    typealias Method = @convention(c) (AnyObject, Selector, UITextRange) -> [UITextSelectionRect]
                    guard let method = orig.method(for: selector) else { return orig }
                    let function = unsafeBitCast(method, to: Method.self)
                    let rects = function(orig, selector, range)

                    let point = view.convert(point, to: orig)
                    if rects.contains(where: { $0.rect.contains(point) }) {
                        return orig
                    }
                }
            }
        }
        return super.hitTest(point, with: event)
    }

//    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
//        let orig = collectionNode.hitTest(convert(point, to: collectionNode), with: event)
//        print(orig as Any)
//        return super.point(inside: point, with: event)
//    }
}

// MARK: - Scroll View Delegate
extension ZoomableCollectionView: UIScrollViewDelegate {

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        collectionNode.contentOffset = scrollView.contentOffset
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // cancel double tap zoom if user starts scrolling mid zoom
        cancelZoomAnimation()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard
            let layout = layout as? ZoomableLayoutProtocol,
            layout.getScale() != scrollView.zoomScale
        else { return }
        layout.setScale(scrollView.zoomScale)
        self.layout.invalidateLayout()
        onZoomScaleChanged?(scrollView.zoomScale)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        dummyZoomView
    }
}

// MARK: - Double Tap Gesture
extension ZoomableCollectionView {
    private struct ZoomAnimationState {
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        let startScale: CGFloat
        let targetScale: CGFloat
        let startOffset: CGPoint
        let xLoc: CGFloat
        let yLoc: CGFloat
        let zoomOut: Bool
    }

    private func cancelZoomAnimation() {
        zoomDisplayLink?.invalidate()
        zoomDisplayLink = nil
        zoomAnimation = nil
    }

    // simulates an animated zoom synced to the display refresh rate
    // necessary since zoom toRect doesn't call scrollViewDidZoom
    @MainActor
    @objc func handleDoubleTap(_ sender: UITapGestureRecognizer) {
        cancelZoomAnimation()

        let location = sender.location(in: sender.view)
        let bounds = scrollNode.view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let startOffset = scrollNode.view.contentOffset
        let xLoc = (location.x - startOffset.x) / bounds.width
        let yLoc = (location.y - startOffset.y) / bounds.height
        let startScale = scrollNode.view.zoomScale
        let zoomOut = startScale > 1
        let targetScale: CGFloat = zoomOut ? 1 : 2

        zoomAnimation = ZoomAnimationState(
            startTime: CACurrentMediaTime(),
            duration: 0.26,
            startScale: startScale,
            targetScale: targetScale,
            startOffset: startOffset,
            xLoc: xLoc,
            yLoc: yLoc,
            zoomOut: zoomOut
        )

        let link = CADisplayLink(target: self, selector: #selector(handleZoomDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        zoomDisplayLink = link
    }

    @MainActor
    @objc private func handleZoomDisplayLink(_ displayLink: CADisplayLink) {
        guard let state = zoomAnimation else {
            cancelZoomAnimation()
            return
        }

        let elapsed = CACurrentMediaTime() - state.startTime
        let rawProgress = min(max(elapsed / state.duration, 0), 1)
        // Smooth cubic ease-in-out
        let eased: CGFloat = if rawProgress < 0.5 {
            CGFloat(4 * rawProgress * rawProgress * rawProgress)
        } else {
            CGFloat(1 - pow(-2 * rawProgress + 2, 3) / 2)
        }

        let scale = state.startScale + (state.targetScale - state.startScale) * eased
        let bounds = scrollNode.view.bounds

        scrollNode.view.zoomScale = scale
        scrollViewDidZoom(scrollNode.view)

        let targetOffset: CGPoint
        if state.zoomOut {
            let denom = max(state.startScale - 1, 0.001)
            let progress = 1 - (scale - 1) / denom
            let newX = state.startOffset.x * (1 - progress)
            targetOffset = CGPoint(x: newX, y: scrollNode.view.contentOffset.y)
        } else {
            let xStep = (scale - 1) * bounds.width
            let yStep = (scale - 1) * bounds.height
            let newX = min(max(0, 2 * xStep * state.xLoc - xStep / 2), xStep)
            let newY = state.startOffset.y + min(max(0, 2 * yStep * state.yLoc - yStep / 2), yStep) + (scale - 1) * state.startOffset.y
            targetOffset = CGPoint(x: newX, y: newY)
        }
        scrollNode.view.setContentOffset(targetOffset, animated: false)

        if rawProgress >= 1 {
            cancelZoomAnimation()
        }
    }
}
