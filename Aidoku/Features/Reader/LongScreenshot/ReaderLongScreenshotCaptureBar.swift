//
//  ReaderLongScreenshotCaptureBar.swift
//  Aidoku
//
//  Floating bottom control pill displayed while the user manually scrolls or flips
//  through pages to define the range of a long screenshot.
//

import UIKit

final class ReaderLongScreenshotCaptureBar: UIView {
    var onReset: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFinish: (() -> Void)?

    private let blurView: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let iconView: UIImageView = {
        let view = UIImageView(
            image: UIImage(
                systemName: "camera.viewfinder",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            )
        )
        view.tintColor = .tintColor
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var resetButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(
            UIImage(
                systemName: "arrow.counterclockwise",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            ),
            for: .normal
        )
        button.accessibilityLabel = NSLocalizedString("LONG_SCREENSHOT_RESET")
        button.addTarget(self, action: #selector(handleReset), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var cancelButton: UIButton = {
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 13, weight: .medium)
            return outgoing
        }
        config.title = NSLocalizedString("CANCEL")
        let button = UIButton(configuration: config)
        button.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var finishButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 13, weight: .semibold)
            return outgoing
        }
        config.title = NSLocalizedString("DONE")
        let button = UIButton(configuration: config)
        button.addTarget(self, action: #selector(handleFinish), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        layer.cornerRadius = 24
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        clipsToBounds = true

        addSubview(blurView)
        addSubview(iconView)
        addSubview(statusLabel)
        addSubview(resetButton)
        addSubview(cancelButton)
        addSubview(finishButton)

        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        resetButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        finishButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 48),

            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),

            statusLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: resetButton.leadingAnchor, constant: -8),

            resetButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -6),
            resetButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            resetButton.widthAnchor.constraint(equalToConstant: 28),
            resetButton.heightAnchor.constraint(equalToConstant: 28),

            cancelButton.trailingAnchor.constraint(equalTo: finishButton.leadingAnchor, constant: -6),
            cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            finishButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            finishButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        statusLabel.text = NSLocalizedString("LONG_SCREENSHOT_CAPTURE_HINT")
    }

    func updateStatus(pageCount: Int, estimatedHeightPixels: Int) {
        let baseText = String(format: NSLocalizedString("LONG_SCREENSHOT_CAPTURE_STATUS_FORMAT"), max(pageCount, 1))
        if estimatedHeightPixels > ReaderLongScreenshotService.maxSingleImageHeightPixels {
            statusLabel.text = "\(baseText) · \(NSLocalizedString("LONG_SCREENSHOT_AUTO_SPLIT_HINT"))"
            statusLabel.textColor = .systemOrange
        } else {
            statusLabel.text = baseText
            statusLabel.textColor = .label
        }
    }

    @objc private func handleReset() {
        onReset?()
    }

    @objc private func handleCancel() {
        onCancel?()
    }

    @objc private func handleFinish() {
        onFinish?()
    }
}
