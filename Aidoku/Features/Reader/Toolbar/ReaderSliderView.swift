//
//  ReaderSliderView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 1/20/22.
//

import UIKit

class ReaderSliderView: UIControl {
    enum SliderDirection {
        case forward
        case backward
    }

    var direction: SliderDirection = .forward {
        didSet {
            thumbPositionConstraint?.isActive = false
            trackPositionConstraint?.isActive = false
            if direction == .forward {
                thumbPositionConstraint = thumbView.leadingAnchor.constraint(
                    equalTo: leadingAnchor,
                    constant: Self.trackInset - Self.thumbWidth / 2
                )
                trackPositionConstraint = progressedTrackView.leadingAnchor.constraint(
                    equalTo: leadingAnchor,
                    constant: Self.trackInset
                )
            } else {
                thumbPositionConstraint = thumbView.trailingAnchor.constraint(
                    equalTo: trailingAnchor,
                    constant: Self.thumbWidth / 2 - Self.trackInset
                )
                trackPositionConstraint = progressedTrackView.trailingAnchor.constraint(
                    equalTo: trailingAnchor,
                    constant: -Self.trackInset
                )
            }
            thumbPositionConstraint?.isActive = true
            trackPositionConstraint?.isActive = true
        }
    }

    var minimumValue: CGFloat = 0
    var maximumValue: CGFloat = 1
    var onTrackingStateChanged: ((Bool) -> Void)?
    var thumbCenterX: CGFloat {
        positionForValue(currentValue)
    }
    var currentValue: CGFloat = 0 {
        didSet {
            let boundedValue = boundValue(
                currentValue,
                toLowerValue: minimumValue,
                upperValue: maximumValue
            )
            if currentValue != boundedValue {
                currentValue = boundedValue
                return
            }
            updateLayerFrames()
        }
    }

    private lazy var trackView = {
        let trackView = UIView()
        trackView.backgroundColor = .secondarySystemFill
        trackView.layer.cornerRadius = 4.5
        trackView.isUserInteractionEnabled = true
        return trackView
    }()
    private lazy var progressedTrackView = {
        let progressedTrackView = UIView()
        progressedTrackView.backgroundColor = tintColor
        progressedTrackView.layer.cornerRadius = 4.5
        progressedTrackView.isUserInteractionEnabled = true
        return progressedTrackView
    }()
    private lazy var thumbView = {
        let thumbView = UIView()
        thumbView.isUserInteractionEnabled = false
        return thumbView
    }()

    private lazy var grabberView: UIView = {
        let grabberView: UIView
        if #available(iOS 26.0, *) {
            // same aspect ratio as a UISlider knob
            grabberView = {
                let grabberView = LiquidLensView(frame: .init(x: 0, y: 0, width: 18.5, height: 12))
                grabberView.restingBackgroundColor = .white
                return grabberView as UIView
            }()
            grabberView.layer.shadowPath = UIBezierPath(roundedRect: grabberView.bounds, cornerRadius: 6).cgPath
        } else {
            grabberView = UIView(frame: .init(x: 0, y: 0, width: 10, height: 10))
            grabberView.backgroundColor = .white
            grabberView.layer.shadowPath = UIBezierPath(roundedRect: grabberView.bounds, cornerRadius: 5).cgPath
        }
        grabberView.layer.shadowRadius = 1.5
        grabberView.layer.shadowOffset = CGSize(width: 0, height: 1)
        grabberView.layer.shadowColor = UIColor.black.cgColor
        grabberView.layer.shadowOpacity = 0.1
        grabberView.layer.cornerRadius = grabberView.frame.height / 2
        return grabberView
    }()

    private static let trackInset: CGFloat = 5
    private static let thumbWidth: CGFloat = 30

    private var trackWidthConstraint: NSLayoutConstraint?
    private var trackPositionConstraint: NSLayoutConstraint?
    private var thumbPositionConstraint: NSLayoutConstraint?

    private var touchDownLocation = CGPoint()
    private var dragOffsetX: CGFloat = 0
    private var hasDraggedBeyondSlop = false
    private static let thumbGrabToleranceX: CGFloat = 12
    private static let dragSlopX: CGFloat = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
        constrain()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        thumbView.addSubview(grabberView)

        addSubview(trackView)
        addSubview(progressedTrackView)
        addSubview(thumbView)
    }

    func constrain() {
        trackView.translatesAutoresizingMaskIntoConstraints = false
        progressedTrackView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        grabberView.translatesAutoresizingMaskIntoConstraints = false

        trackWidthConstraint = progressedTrackView.widthAnchor.constraint(equalToConstant: Self.trackInset)
        trackWidthConstraint?.isActive = true
        trackPositionConstraint = progressedTrackView.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: Self.trackInset
        )
        trackPositionConstraint?.isActive = true
        thumbPositionConstraint = thumbView.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: Self.trackInset - Self.thumbWidth / 2
        )
        thumbPositionConstraint?.isActive = true

        NSLayoutConstraint.activate([
            trackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.trackInset),
            trackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trackInset),
            trackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            trackView.heightAnchor.constraint(equalToConstant: 9),

            progressedTrackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressedTrackView.heightAnchor.constraint(equalToConstant: 9),

            thumbView.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbView.heightAnchor.constraint(equalToConstant: Self.thumbWidth),
            thumbView.widthAnchor.constraint(equalToConstant: Self.thumbWidth),

            grabberView.centerXAnchor.constraint(equalTo: thumbView.centerXAnchor),
            grabberView.centerYAnchor.constraint(equalTo: thumbView.centerYAnchor),
            grabberView.heightAnchor.constraint(equalToConstant: grabberView.bounds.height),
            grabberView.widthAnchor.constraint(equalToConstant: grabberView.bounds.width)
        ])
    }

    override func layoutSubviews() {
        updateLayerFrames()
        super.layoutSubviews()
    }

    override func tintColorDidChange() {
        progressedTrackView.backgroundColor = tintColor
    }

    private func updateLayerFrames() {
        guard bounds.width > Self.trackInset * 2 else { return }

        let position = positionForValue(currentValue)
        if direction == .forward {
            trackWidthConstraint?.constant = position - Self.trackInset
            thumbPositionConstraint?.constant = position - Self.thumbWidth / 2
        } else {
            trackWidthConstraint?.constant = bounds.width - Self.trackInset - position
            thumbPositionConstraint?.constant = position + Self.thumbWidth / 2 - bounds.width
        }
    }
}

extension ReaderSliderView {
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let trackWidth = bounds.width - Self.trackInset * 2
        guard trackWidth > 0 else { return false }

        let location = touch.location(in: self)
        touchDownLocation = location
        hasDraggedBeyondSlop = false

        let currentThumbX = positionForValue(currentValue)
        let tappedOnThumb = abs(location.x - currentThumbX) <= Self.thumbGrabToleranceX
        if tappedOnThumb {
            dragOffsetX = location.x - currentThumbX
        } else {
            // Jump directly to the exact tapped position on the track and anchor
            // any subsequent drag directly under the finger (zero offset drift).
            dragOffsetX = 0
            currentValue = value(forLocationX: location.x)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateLayerFrames()
            CATransaction.commit()
            sendActions(for: .valueChanged)
        }

        thumbView.tag = 1
        onTrackingStateChanged?(true)
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseInOut) {
            self.grabberView.transform = CGAffineTransform(scaleX: 3/2, y: 3/2)
            if #available(iOS 26.0, *) {
                (self.grabberView as? LiquidLensView)?.setLifted(true, animated: true)
            }
        }
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let location = touch.location(in: self)

        if !hasDraggedBeyondSlop {
            // Ignore micro finger-roll jitter during quick taps on the progress bar
            // so tapping a spot stays locked to the exact tapped position.
            if abs(location.x - touchDownLocation.x) < Self.dragSlopX {
                return true
            }
            hasDraggedBeyondSlop = true
        }

        if thumbView.tag == 1 {
            currentValue = value(forLocationX: location.x - dragOffsetX)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        updateLayerFrames()

        CATransaction.commit()

        sendActions(for: .valueChanged)

        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        thumbView.tag = 0
        onTrackingStateChanged?(false)
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseInOut) {
            self.grabberView.transform = .identity
            if #available(iOS 26.0, *) {
                (self.grabberView as? LiquidLensView)?.setLifted(false, animated: true)
            }
        }
        sendActions(for: .editingDidEnd)
    }

    override func cancelTracking(with event: UIEvent?) {
        endTracking(nil, with: event)
    }
}

extension ReaderSliderView {
    func move(toValue value: CGFloat) {
        currentValue = value
    }

    private func value(forLocationX locationX: CGFloat) -> CGFloat {
        let trackWidth = max(bounds.width - Self.trackInset * 2, 1)
        let clampedX = min(max(locationX - Self.trackInset, 0), trackWidth)
        let fraction = clampedX / trackWidth
        if direction == .forward {
            return boundValue(
                minimumValue + (maximumValue - minimumValue) * fraction,
                toLowerValue: minimumValue,
                upperValue: maximumValue
            )
        } else {
            return boundValue(
                maximumValue - (maximumValue - minimumValue) * fraction,
                toLowerValue: minimumValue,
                upperValue: maximumValue
            )
        }
    }

    private func positionForValue(_ value: CGFloat) -> CGFloat {
        let trackWidth = max(bounds.width - Self.trackInset * 2, 0)
        if direction == .forward {
            return Self.trackInset + trackWidth * value
        } else {
            return bounds.width - Self.trackInset - trackWidth * value
        }
    }

    private func boundValue(_ value: CGFloat, toLowerValue lowerValue: CGFloat, upperValue: CGFloat) -> CGFloat {
        min(max(value, lowerValue), upperValue)
    }
}
