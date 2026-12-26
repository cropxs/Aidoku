//
//  ReaderToolbarView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/15/22.
//

import Combine
import UIKit

class ReaderToolbarView: UIView {
    var currentPageValue: Int? {
        didSet {
            if oldValue != currentPageValue {
                let feedbackGenerator = UISelectionFeedbackGenerator()
                feedbackGenerator.selectionChanged()
            }
        }
    }
    var currentPage: Int? {
        didSet { updatePageLabels() }
    }
    var totalPages: Int? {
        didSet { updatePageLabels() }
    }

    /// Tapped when the bottom-left close button is used.
    var onCloseTap: (() -> Void)?
    /// Tapped when the bottom "previous chapter" button is used.
    var onPreviousChapterTap: (() -> Void)?
    /// Tapped when the bottom "next chapter" button is used.
    var onNextChapterTap: (() -> Void)?

    var hasPreviousChapter: Bool = true {
        didSet { updateChapterButtonStates() }
    }
    var hasNextChapter: Bool = true {
        didSet { updateChapterButtonStates() }
    }
    /// True while a chapter switch started from these buttons is still
    /// loading its page list: the buttons stay disabled so a second tap
    /// cannot queue up another switch (and skip a chapter) before the
    /// first one lands.
    var isSwitchingChapter: Bool = false {
        didSet { updateChapterButtonStates() }
    }

    private func updateChapterButtonStates() {
        previousChapterButton.isEnabled = hasPreviousChapter && !isSwitchingChapter
        nextChapterButton.isEnabled = hasNextChapter && !isSwitchingChapter
    }

    let sliderView = ReaderSliderView()
    private let mangaChapterLabel = UILabel()
    private let incognitoModeLabel = UILabel()
    private let currentPageLabel = UILabel()
    private var sliderBubbleCenterXConstraint: NSLayoutConstraint?

    private lazy var sliderBubbleView: UIVisualEffectView = {
        let bubble = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        bubble.layer.cornerRadius = 14
        bubble.layer.cornerCurve = .continuous
        bubble.clipsToBounds = true
        bubble.layer.borderWidth = 0.5
        bubble.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        bubble.isUserInteractionEnabled = false
        bubble.alpha = 0
        bubble.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)

        bubble.contentView.addSubview(sliderBubbleLabel)
        sliderBubbleLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sliderBubbleLabel.topAnchor.constraint(equalTo: bubble.contentView.topAnchor, constant: 5),
            sliderBubbleLabel.bottomAnchor.constraint(equalTo: bubble.contentView.bottomAnchor, constant: -5),
            sliderBubbleLabel.leadingAnchor.constraint(equalTo: bubble.contentView.leadingAnchor, constant: 12),
            sliderBubbleLabel.trailingAnchor.constraint(equalTo: bubble.contentView.trailingAnchor, constant: -12)
        ])
        return bubble
    }()

    private lazy var sliderBubbleLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        label.textAlignment = .center
        return label
    }()

    private lazy var closeButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        configuration.contentInsets = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = NSLocalizedString("CLOSE_READER")
        button.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        return button
    }()

    private lazy var previousChapterButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString("PREVIOUS_CHAPTER")
        configuration.contentInsets = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 13, weight: .medium)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(previousChapterButtonTapped), for: .touchUpInside)
        return button
    }()

    private lazy var nextChapterButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString("NEXT_CHAPTER")
        configuration.contentInsets = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 13, weight: .medium)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(nextChapterButtonTapped), for: .touchUpInside)
        return button
    }()

    private var cancellables: [AnyCancellable] = []

    init() {
        super.init(frame: .zero)
        configure()
        constrain()
        observe()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        clipsToBounds = false

        mangaChapterLabel.font = .systemFont(ofSize: 12)
        mangaChapterLabel.textColor = .secondaryLabel
        mangaChapterLabel.textAlignment = .center
        mangaChapterLabel.lineBreakMode = .byTruncatingTail
        addSubview(mangaChapterLabel)

        incognitoModeLabel.font = .systemFont(ofSize: 10)
        incognitoModeLabel.textColor = .secondaryLabel
        incognitoModeLabel.textAlignment = .left
        incognitoModeLabel.isHidden = !AppSettings.general.incognitoMode.get()
        addSubview(incognitoModeLabel)

        currentPageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        currentPageLabel.textColor = .label
        currentPageLabel.textAlignment = .center
        currentPageLabel.sizeToFit()
        // Let the page count give way first on narrow screens, so the
        // chapter buttons never get pushed off the bar.
        currentPageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(currentPageLabel)

        sliderView.semanticContentAttribute = .playback // for rtl languages
        sliderView.onTrackingStateChanged = { [weak self] isTracking in
            self?.setSliderBubbleVisible(isTracking)
        }
        addSubview(sliderView)
        addSubview(sliderBubbleView)

        addSubview(closeButton)
        addSubview(previousChapterButton)
        addSubview(nextChapterButton)
    }

    func constrain() {
        mangaChapterLabel.translatesAutoresizingMaskIntoConstraints = false
        incognitoModeLabel.translatesAutoresizingMaskIntoConstraints = false
        currentPageLabel.translatesAutoresizingMaskIntoConstraints = false
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        previousChapterButton.translatesAutoresizingMaskIntoConstraints = false
        nextChapterButton.translatesAutoresizingMaskIntoConstraints = false
        sliderView.translatesAutoresizingMaskIntoConstraints = false
        sliderBubbleView.translatesAutoresizingMaskIntoConstraints = false

        let bubbleCenterX = sliderBubbleView.centerXAnchor.constraint(equalTo: sliderView.leadingAnchor, constant: 20)
        sliderBubbleCenterXConstraint = bubbleCenterX

        let centeredPageConstraint = currentPageLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        centeredPageConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            // "MangaTitle-ChapterTitle" under the slider, centered in
            // the gap between the slider (bottom at 28pt) and the
            // button row (top at ~62pt): its center sits at 45pt.
            mangaChapterLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            mangaChapterLabel.centerYAnchor.constraint(equalTo: topAnchor, constant: 45),
            mangaChapterLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            mangaChapterLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            incognitoModeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            incognitoModeLabel.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -19),

            closeButton.leadingAnchor.constraint(equalTo: incognitoModeLabel.trailingAnchor, constant: 8),
            closeButton.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -19),

            previousChapterButton.trailingAnchor.constraint(equalTo: nextChapterButton.leadingAnchor, constant: -14),
            previousChapterButton.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -19),

            centeredPageConstraint,
            currentPageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 8),
            currentPageLabel.trailingAnchor.constraint(lessThanOrEqualTo: previousChapterButton.leadingAnchor, constant: -8),
            currentPageLabel.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -19),

            nextChapterButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            nextChapterButton.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -19),

            sliderView.heightAnchor.constraint(equalToConstant: 12),
            sliderView.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            sliderView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            sliderView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            sliderBubbleView.bottomAnchor.constraint(equalTo: sliderView.topAnchor, constant: -12),
            bubbleCenterX
        ])
    }

    func observe() {
        NotificationCenter.default.publisher(for: .init(AppSettings.general.incognitoMode.key))
            .sink { [weak self] _ in
                guard let self else { return }
                self.incognitoModeLabel.isHidden = !AppSettings.general.incognitoMode.get()
                // Keep the label zero-width while hidden so the chapter
                // button stays at the leading edge.
                self.incognitoModeLabel.text = AppSettings.general.incognitoMode.get()
                    ? NSLocalizedString("INCOGNITO_MODE")
                    : nil
            }
            .store(in: &cancellables)
    }

    // allow slider thumb to be touched outside bounds, and taps
    // anywhere on the slider's expanded vertical strip (without overlapping
    // the bottom action buttons) to reach it accurately
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha >= 0.01 else { return nil }
        if
            !sliderView.isHidden,
            sliderView.isUserInteractionEnabled,
            sliderView.frame.insetBy(dx: -8, dy: -16).contains(point)
        {
            return sliderView
        }
        for subview in subviews where subview is ReaderSliderView {
            if subview.bounds.contains(convert(point, to: subview))
                || subview.subviews.contains(where: { $0.bounds.contains(convert(point, to: $0)) }) {
                return subview
            }
        }
        return super.hitTest(point, with: event)
    }

    @objc private func closeButtonTapped() {
        animateTap(on: closeButton)
        onCloseTap?()
    }

    @objc private func previousChapterButtonTapped() {
        animateTap(on: previousChapterButton)
        onPreviousChapterTap?()
    }

    @objc private func nextChapterButtonTapped() {
        animateTap(on: nextChapterButton)
        onNextChapterTap?()
    }

    /// Brief press effect so a tap reads as acknowledged at once, even
    /// while the next chapter is still loading its pages.
    private func animateTap(on button: UIButton) {
        UIView.animate(withDuration: 0.08, animations: {
            button.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }, completion: { _ in
            UIView.animate(withDuration: 0.12) {
                button.transform = .identity
            }
        })
    }

    func displayPage(_ page: Int) {
        guard let totalPages = totalPages else {
            return
        }
        var page = page
        if page > totalPages {
            page = totalPages
        } else if page < 1 {
            page = 1
        }
        currentPageLabel.text = String(format: NSLocalizedString("%i_OF_%i"), page, totalPages)
        currentPageValue = page
        updateSliderBubble(page: page, totalPages: totalPages)
    }

    private func setSliderBubbleVisible(_ visible: Bool) {
        if visible, let totalPages {
            let page = currentPageValue ?? currentPage ?? 1
            updateSliderBubble(page: page, totalPages: totalPages)
        }
        UIView.animate(
            withDuration: visible ? 0.15 : 0.18,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut]
        ) {
            self.sliderBubbleView.alpha = visible ? 1 : 0
            self.sliderBubbleView.transform = visible ? .identity : CGAffineTransform(scaleX: 0.88, y: 0.88)
        }
    }

    private func updateSliderBubble(page: Int, totalPages: Int) {
        sliderBubbleLabel.text = "\(page) / \(totalPages)"
        sliderBubbleView.layoutIfNeeded()
        let bubbleWidth = max(sliderBubbleView.bounds.width, sliderBubbleLabel.intrinsicContentSize.width + 24)
        let sliderWidth = sliderView.bounds.width
        guard sliderWidth > 0 else { return }
        let halfWidth = bubbleWidth / 2
        let rawCenterX = sliderView.thumbCenterX
        let clampedX = min(max(rawCenterX, halfWidth), max(halfWidth, sliderWidth - halfWidth))
        sliderBubbleCenterXConstraint?.constant = clampedX
    }

    func updatePageLabels() {
        guard var currentPage = currentPage, let totalPages = totalPages else {
            currentPageLabel.text = nil
            return
        }

        if currentPage > totalPages {
            currentPage = totalPages
        } else if currentPage < 1 {
            currentPage = 1
        }
        currentPageLabel.text = String(format: NSLocalizedString("%i_OF_%i"), currentPage, totalPages)
        incognitoModeLabel.text = AppSettings.general.incognitoMode.get()
            ? NSLocalizedString("INCOGNITO_MODE")
            : nil
    }

    func updateSliderPosition() {
        guard let currentPage = currentPage, let totalPages = totalPages else { return }
        sliderView.move(toValue: CGFloat(currentPage - 1) / max(CGFloat(totalPages - 1), 1))
    }

    /// "MangaTitle-ChapterTitle" under the slider; just the manga title
    /// when the chapter has no title.
    func setMangaChapterTitle(mangaTitle: String, chapterTitle: String?) {
        let manga = mangaTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if manga.isEmpty {
            mangaChapterLabel.text = chapter.isEmpty ? nil : chapter
        } else if chapter.isEmpty {
            mangaChapterLabel.text = manga
        } else {
            mangaChapterLabel.text = "\(manga)-\(chapter)"
        }
    }
}

/// Transparent touch strip pinned just above the reader's bottom bar
/// (Solution A for slider mis-taps). Taps that land just above the
/// bar are forwarded to the slider, so they jump the slider instead
/// of hitting the page and hiding the bars. It is a UIControl, so the
/// bar-toggle tap gesture's delegate refuses touches on it — it only
/// accepts touches outside controls — and no delegate change is
/// needed. Forwarding uses the slider's own tracking, so tap-to-jump,
/// drag, RTL direction and the thumb animation all behave exactly
/// like touching the slider itself.
final class ReaderSliderExtensionView: UIControl {
    weak var slider: ReaderSliderView?

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let slider else { return false }
        return slider.beginTracking(touch, with: event)
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let slider else { return false }
        return slider.continueTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        slider?.endTracking(touch, with: event)
    }

    override func cancelTracking(with event: UIEvent?) {
        slider?.cancelTracking(with: event)
    }
}
