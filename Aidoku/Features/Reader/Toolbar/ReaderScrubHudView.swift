//
//  ReaderScrubHudView.swift
//  Aidoku
//
//  Created for horizontal swipe progress scrubbing HUD.
//

import UIKit

/// Translucent floating HUD pill displayed while horizontally swiping to scrub reading progress.
final class ReaderScrubHudView: UIView {
    private let blurView: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let pageLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        label.textColor = .label
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let progressTrack: UIView = {
        let view = UIView()
        view.backgroundColor = .secondarySystemFill
        view.layer.cornerRadius = 2
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let progressFill: UIView = {
        let view = UIView()
        view.layer.cornerRadius = 2
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private var fillWidthConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        isUserInteractionEnabled = false
        layer.cornerRadius = 18
        layer.masksToBounds = true
        alpha = 0
        isHidden = true

        progressFill.backgroundColor = tintColor

        addSubview(blurView)
        addSubview(pageLabel)
        addSubview(progressTrack)
        progressTrack.addSubview(progressFill)

        let widthConstraint = progressFill.widthAnchor.constraint(equalToConstant: 0)
        fillWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            pageLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            pageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            pageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),

            progressTrack.topAnchor.constraint(equalTo: pageLabel.bottomAnchor, constant: 8),
            progressTrack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            progressTrack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            progressTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            progressTrack.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            widthConstraint
        ])
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        progressFill.backgroundColor = tintColor
    }

    func update(page: Int, totalPages: Int, progress: CGFloat) {
        let clampedTotal = max(totalPages, 1)
        let clampedPage = min(max(page, 1), clampedTotal)
        let clampedProgress = min(max(progress, 0), 1)
        let percent = Int((clampedProgress * 100).rounded())
        pageLabel.text = "\(clampedPage) / \(clampedTotal) · \(percent)%"
        let trackWidth = progressTrack.bounds.width > 0 ? progressTrack.bounds.width : 120
        fillWidthConstraint?.constant = trackWidth * clampedProgress
    }
}
