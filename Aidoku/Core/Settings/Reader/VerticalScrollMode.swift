//
//  VerticalScrollMode.swift
//  Aidoku
//
//  Selectable vertical scrolling / paging feel modes in the reader.
//

import UIKit

extension ReaderSettings {
    enum VerticalScrollMode: String, SettingsValue, CaseIterable {
        case standard
        case smoothCoasting
        case snappyPaging

        var title: String {
            switch self {
                case .standard: NSLocalizedString("VERTICAL_SCROLL_STANDARD")
                case .smoothCoasting: NSLocalizedString("VERTICAL_SCROLL_SMOOTH")
                case .snappyPaging: NSLocalizedString("VERTICAL_SCROLL_SNAPPY")
            }
        }

        var shortTitle: String {
            switch self {
                case .standard: NSLocalizedString("VERTICAL_SCROLL_STANDARD_SHORT")
                case .smoothCoasting: NSLocalizedString("VERTICAL_SCROLL_SMOOTH_SHORT")
                case .snappyPaging: NSLocalizedString("VERTICAL_SCROLL_SNAPPY_SHORT")
            }
        }

        var symbolName: String {
            switch self {
                case .standard: "scroll"
                case .smoothCoasting: "wind"
                case .snappyPaging: "rectangle.stack"
            }
        }

        var decelerationRate: UIScrollView.DecelerationRate {
            switch self {
                case .standard: .normal
                case .smoothCoasting: UIScrollView.DecelerationRate(rawValue: 0.9992)
                case .snappyPaging: .fast
            }
        }

        var tapStepMultiplier: CGFloat {
            switch self {
                case .standard: 2 / 3
                case .smoothCoasting: 0.85
                case .snappyPaging: 0.88
            }
        }

        func tapAnimated(defaultAnimateSetting: Bool) -> Bool {
            self != .standard || defaultAnimateSetting
        }

        func adjustTargetContentOffset(
            _ targetContentOffset: UnsafeMutablePointer<CGPoint>,
            in scrollView: UIScrollView,
            velocity: CGPoint,
            dragStartY: CGFloat,
            viewportHeight: CGFloat
        ) {
            let minY = -scrollView.adjustedContentInset.top
            let maxY = max(
                minY,
                scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
            )

            switch self {
                case .standard:
                    return
                case .smoothCoasting:
                    guard abs(velocity.y) > 0.25 else { return }
                    let currentY = scrollView.contentOffset.y
                    let projectedY = targetContentOffset.pointee.y
                    let boostedY = currentY + (projectedY - currentY) * 1.45
                    targetContentOffset.pointee.y = min(max(boostedY, minY), maxY)
                case .snappyPaging:
                    let step = max(viewportHeight * 0.88, 120)
                    let currentY = scrollView.contentOffset.y
                    let dragDelta = currentY - dragStartY
                    let steps: CGFloat
                    if abs(velocity.y) > 0.15 {
                        let direction: CGFloat = velocity.y > 0 ? 1 : -1
                        let magnitude: CGFloat = abs(velocity.y) > 3.8 ? 3 : (abs(velocity.y) > 2.2 ? 2 : 1)
                        steps = direction * magnitude
                    } else if abs(dragDelta) > viewportHeight * 0.18 {
                        steps = dragDelta > 0 ? 1 : -1
                    } else if abs(dragDelta) > 48 {
                        steps = 0
                    } else {
                        return
                    }
                    let targetY = min(max(dragStartY + steps * step, minY), maxY)
                    targetContentOffset.pointee.y = targetY
            }
        }
    }
}
