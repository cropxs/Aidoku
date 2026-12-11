//
//  MangaGridCell.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 7/24/22.
//

import AidokuRunner
import Gifu
import Nuke
import UIKit

class MangaGridCell: UICollectionViewCell {
    var identifier: MangaIdentifier?

    var title: String? {
        get {
            titleLabel.text
        }
        set {
            let resolved = newValue ?? NSLocalizedString("UNTITLED")
            titleLabel.text = resolved
            belowTitleLabel.text = resolved
        }
    }

    var showsBookmark: Bool {
        get {
            !bookmarkView.isHidden
        }
        set {
            bookmarkView.isHidden = !newValue
        }
    }

    var showsPinnedBadge: Bool = false {
        didSet {
            pinBadgeView.isHidden = !showsPinnedBadge
            statusStackView.isHidden = !showsPinnedBadge && !showsLockedCoverBadge
        }
    }

    var showsLockedCoverBadge: Bool = false {
        didSet {
            lockBadgeView.isHidden = !showsLockedCoverBadge
            statusStackView.isHidden = !showsPinnedBadge && !showsLockedCoverBadge
        }
    }

    var showsTitleBelowCover: Bool = false {
        didSet {
            guard showsTitleBelowCover != oldValue else { return }
            updateTitlePlacement()
        }
    }

    var badgeNumber: Int {
        get { badgeView.badgeNumber }
        set { badgeView.badgeNumber = newValue }
    }
    var badgeNumber2: Int {
        get { badgeView.badgeNumber2 }
        set { badgeView.badgeNumber2 = newValue }
    }

    private let coverContainerView = UIView()
    let imageView = GIFImageView()
    private let titleLabel = UILabel()
    private let belowTitleLabel = UILabel()
    private let overlayView = UIView()
    private let gradient = CAGradientLayer()

    private lazy var badgeView = DoubleBadgeView()

    private let bookmarkView = UIImageView()
    private let statusStackView = UIStackView()
    private lazy var pinBadgeView = Self.makeStatusPill(systemName: "pin.fill")
    private lazy var lockBadgeView = Self.makeStatusPill(systemName: "lock.fill")
    private let highlightView = UIView()

    private var coverBottomConstraint: NSLayoutConstraint?

    private static let placeholderImage = UIImage(named: "MangaPlaceholder")

    private var url: String?
    private var requestedOriginalUrl: String?
    private var loadedOriginalUrl: String?
    private var hasLoadedCover = false
    private var imageTask: ImageTask?
    private var retryTask: Task<Void, Never>?
    var isEditing = false

    // shadow shown when in selection mode
    private lazy var shadowOverlayView: UIView = {
        let shadowOverlayView = UIView()
        shadowOverlayView.alpha = 0
        shadowOverlayView.backgroundColor = UIColor(white: 0, alpha: 0.5)
        shadowOverlayView.layer.cornerRadius = Self.coverCornerRadius
        shadowOverlayView.layer.cornerCurve = .continuous
        shadowOverlayView.translatesAutoresizingMaskIntoConstraints = false
        return shadowOverlayView
    }()

    private lazy var selectionView = SelectionCheckView(style: .bordered)

    private var badgeConstraints: [NSLayoutConstraint] = []

    static let coverCornerRadius: CGFloat = 8
    static let belowTitleAreaHeight: CGFloat = 38

    private static func makeStatusPill(systemName: String) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        container.layer.cornerRadius = 10
        container.layer.cornerCurve = .continuous
        container.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView()
        let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        icon.image = UIImage(systemName: systemName, withConfiguration: config)
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(icon)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 20),
            container.heightAnchor.constraint(equalToConstant: 20),
            icon.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        container.isHidden = true
        return container
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
        constrain()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        contentView.clipsToBounds = false

        coverContainerView.clipsToBounds = true
        coverContainerView.layer.cornerRadius = Self.coverCornerRadius
        coverContainerView.layer.cornerCurve = .continuous
        coverContainerView.layer.borderWidth = 0.5
        coverContainerView.layer.borderColor = UIColor.quaternarySystemFill.cgColor
        contentView.addSubview(coverContainerView)

        imageView.image = UIImage(named: "MangaPlaceholder")
        imageView.contentMode = .scaleAspectFill
        coverContainerView.addSubview(imageView)

        gradient.frame = bounds
        gradient.locations = [0.45, 0.75, 1]
        gradient.colors = [
            UIColor(white: 0, alpha: 0).cgColor,
            UIColor(white: 0, alpha: 0.32).cgColor,
            UIColor(white: 0, alpha: 0.78).cgColor
        ]
        gradient.cornerRadius = Self.coverCornerRadius
        gradient.needsDisplayOnBoundsChange = true

        overlayView.layer.insertSublayer(gradient, at: 0)
        overlayView.layer.cornerRadius = Self.coverCornerRadius
        overlayView.layer.cornerCurve = .continuous
        coverContainerView.addSubview(overlayView)

        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowOpacity = 0.45
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        titleLabel.layer.shadowRadius = 2
        coverContainerView.addSubview(titleLabel)

        belowTitleLabel.textColor = .label
        belowTitleLabel.numberOfLines = 2
        belowTitleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        belowTitleLabel.lineBreakMode = .byTruncatingTail
        belowTitleLabel.isHidden = true
        contentView.addSubview(belowTitleLabel)

        coverContainerView.addSubview(badgeView)

        bookmarkView.isHidden = true
        bookmarkView.image = UIImage(named: "bookmark")
        bookmarkView.contentMode = .scaleAspectFit
        coverContainerView.addSubview(bookmarkView)

        statusStackView.axis = .horizontal
        statusStackView.spacing = 4
        statusStackView.alignment = .center
        statusStackView.isHidden = true
        statusStackView.addArrangedSubview(lockBadgeView)
        statusStackView.addArrangedSubview(pinBadgeView)
        coverContainerView.addSubview(statusStackView)

        highlightView.alpha = 0
        highlightView.backgroundColor = UIColor(white: 0, alpha: 0.45)
        highlightView.layer.cornerRadius = Self.coverCornerRadius
        highlightView.layer.cornerCurve = .continuous
        coverContainerView.addSubview(highlightView)

        selectionView.isHidden = true

        coverContainerView.addSubview(shadowOverlayView)
        coverContainerView.addSubview(selectionView)
    }

    func constrain() {
        coverContainerView.translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        belowTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        bookmarkView.translatesAutoresizingMaskIntoConstraints = false
        statusStackView.translatesAutoresizingMaskIntoConstraints = false
        highlightView.translatesAutoresizingMaskIntoConstraints = false
        selectionView.translatesAutoresizingMaskIntoConstraints = false

        let bottomConstraint = coverContainerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        coverBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            coverContainerView.topAnchor.constraint(equalTo: contentView.topAnchor),
            coverContainerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            coverContainerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bottomConstraint,

            imageView.topAnchor.constraint(equalTo: coverContainerView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: coverContainerView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor),

            overlayView.topAnchor.constraint(equalTo: coverContainerView.topAnchor),
            overlayView.leadingAnchor.constraint(equalTo: coverContainerView.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor),
            overlayView.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: coverContainerView.leadingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor, constant: -8),
            titleLabel.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor, constant: -8),

            belowTitleLabel.topAnchor.constraint(equalTo: coverContainerView.bottomAnchor, constant: 4),
            belowTitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            belowTitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            belowTitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),

            badgeView.heightAnchor.constraint(equalToConstant: 20),
            badgeView.topAnchor.constraint(equalTo: coverContainerView.topAnchor, constant: 6),
            badgeView.leadingAnchor.constraint(equalTo: coverContainerView.leadingAnchor, constant: 6),

            bookmarkView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor, constant: -8),
            bookmarkView.topAnchor.constraint(equalTo: coverContainerView.topAnchor),
            bookmarkView.widthAnchor.constraint(equalToConstant: 17),
            bookmarkView.heightAnchor.constraint(equalToConstant: 27),

            statusStackView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor, constant: -6),
            statusStackView.topAnchor.constraint(equalTo: coverContainerView.topAnchor, constant: 6),

            highlightView.topAnchor.constraint(equalTo: coverContainerView.topAnchor),
            highlightView.leftAnchor.constraint(equalTo: coverContainerView.leftAnchor),
            highlightView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor),
            highlightView.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor),

            shadowOverlayView.topAnchor.constraint(equalTo: coverContainerView.topAnchor),
            shadowOverlayView.leadingAnchor.constraint(equalTo: coverContainerView.leadingAnchor),
            shadowOverlayView.trailingAnchor.constraint(equalTo: coverContainerView.trailingAnchor),
            shadowOverlayView.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor),

            selectionView.rightAnchor.constraint(equalTo: coverContainerView.rightAnchor, constant: -10),
            selectionView.bottomAnchor.constraint(equalTo: coverContainerView.bottomAnchor, constant: -10),
            selectionView.widthAnchor.constraint(equalToConstant: 24),
            selectionView.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    private func updateTitlePlacement() {
        coverBottomConstraint?.constant = showsTitleBelowCover ? -Self.belowTitleAreaHeight : 0
        overlayView.isHidden = showsTitleBelowCover
        titleLabel.isHidden = showsTitleBelowCover
        belowTitleLabel.isHidden = !showsTitleBelowCover
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = coverContainerView.bounds
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.stopAnimatingGIF()
        imageView.image = Self.placeholderImage
        url = nil
        requestedOriginalUrl = nil
        loadedOriginalUrl = nil
        hasLoadedCover = false
        imageTask?.cancel()
        imageTask = nil
        retryTask?.cancel()
        retryTask = nil
        highlightView.alpha = 0
        showsPinnedBadge = false
        showsLockedCoverBadge = false
    }
}

extension MangaGridCell {
    func highlight() {
        highlightView.alpha = 1
    }

    func unhighlight(animated: Bool = true) {
        UIView.animate(withDuration: animated ? 0.3 : 0) {
            self.highlightView.alpha = 0
        }
    }

    func setEditing(_ editing: Bool, animated: Bool = true) {
        guard isEditing != editing else { return }
        isEditing = editing
        if editing {
            selectionView.setSelected(false, animated: false)
        }
        if animated {
            if editing {
                self.selectionView.isHidden = false
            }
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                self.shadowOverlayView.alpha = editing ? 1 : 0
            } completion: { _ in
                if !editing {
                    self.selectionView.isHidden = true
                }
            }
        } else {
            self.shadowOverlayView.alpha = editing ? 1 : 0
            self.selectionView.isHidden = !editing
        }
    }

    func setSelected(_ selected: Bool, animated: Bool = true) {
        guard isEditing else { return }
        selectionView.setSelected(selected, animated: animated)
        if animated {
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                self.shadowOverlayView.alpha = selected ? 0 : 1
            }
        } else {
            self.shadowOverlayView.alpha = selected ? 0 : 1
        }
    }
}

extension MangaGridCell {
    func loadImage(url: URL?) async {
        await loadImage(url: url, retryCount: 0)
    }

    private func loadImage(url: URL?, retryCount: Int) async {
        guard let url else {
            if hasLoadedCover || imageView.image !== Self.placeholderImage {
                imageView.stopAnimatingGIF()
                imageView.image = Self.placeholderImage
            }
            self.url = nil
            requestedOriginalUrl = nil
            loadedOriginalUrl = nil
            hasLoadedCover = false
            imageTask?.cancel()
            imageTask = nil
            retryTask?.cancel()
            retryTask = nil
            return
        }

        let targetUrlString = url.absoluteString

        if retryCount == 0 {
            // Skip redundant reloads when this exact cover is already displayed (prevents flicker on reconfigure)
            if hasLoadedCover, loadedOriginalUrl == targetUrlString, imageView.image != nil {
                return
            }
            retryTask?.cancel()
            retryTask = nil
            if requestedOriginalUrl == targetUrlString, let imageTask, imageTask.state == .running {
                return
            }
            if requestedOriginalUrl != targetUrlString {
                imageTask?.cancel()
                imageTask = nil
            }
        }

        requestedOriginalUrl = targetUrlString
        let currentIdentifier = identifier

        let source: AidokuRunner.Source? = if let sourceKey = identifier?.sourceKey {
            await SourceManager.shared.source(for: sourceKey)
        } else {
            nil
        }
        guard requestedOriginalUrl == targetUrlString, identifier == currentIdentifier else { return }

        let rawWidth = coverContainerView.bounds.width > 0 ? coverContainerView.bounds.width : bounds.width
        let targetWidth = ceil(rawWidth > 0 ? rawWidth : 160)
        var processors: [ImageProcessing] = [DownsampleProcessor(width: targetWidth)]
        if let source, source.features.processesCovers {
            processors.append(CoverInterceptorProcessor(source: source))
        }
        let processesCovers = source?.features.processesCovers ?? false

        let fileUrl = url.toAidokuFileUrl()
        let directUrl = fileUrl ?? url
        let directRequest = ImageRequest(
            urlRequest: URLRequest(url: directUrl),
            processors: processors,
            userInfo: [.processesKey: processesCovers]
        )

        if let cachedContainer = ImagePipeline.shared.cache.cachedImage(for: directRequest, caches: [.memory]) {
            self.url = directUrl.absoluteString
            applyLoadedContainer(cachedContainer, originalUrl: targetUrlString, animate: false)
            return
        }

        var urlRequest = URLRequest(url: directUrl)
        let hasDiskCache = ImagePipeline.shared.cache.containsData(for: directRequest)
        if !hasDiskCache, fileUrl == nil, !directUrl.isFileURL, let source {
            urlRequest = await source.getModifiedImageRequest(url: directUrl, context: nil)
            guard requestedOriginalUrl == targetUrlString, identifier == currentIdentifier else { return }
        }

        self.url = (urlRequest.url ?? directUrl).absoluteString

        let request = ImageRequest(
            urlRequest: urlRequest,
            processors: processors,
            userInfo: [.processesKey: processesCovers]
        )

        if let cachedContainer = ImagePipeline.shared.cache.cachedImage(for: request, caches: [.memory]) {
            applyLoadedContainer(cachedContainer, originalUrl: targetUrlString, animate: false)
            return
        }

        imageTask?.cancel()
        imageTask = ImagePipeline.shared.loadImage(with: request) { [weak self] result in
            guard let self else { return }
            switch result {
                case .success(let response):
                    if response.request.imageID != self.url {
                        return
                    }
                    Task { @MainActor in
                        guard self.requestedOriginalUrl == targetUrlString else { return }
                        let shouldAnimate = !self.hasLoadedCover && response.cacheType == nil
                        self.applyLoadedContainer(
                            response.container,
                            originalUrl: targetUrlString,
                            animate: shouldAnimate
                        )
                    }
                case .failure(let error):
                    imageTask = nil
                    guard let currentIdentifier else { return }
                    self.retryTask?.cancel()
                    self.retryTask = Task { @MainActor [weak self] in
                        if let newUrl = await CoverRecovery.recover(from: error, identifier: currentIdentifier),
                           self?.identifier == currentIdentifier {
                            await self?.loadImage(url: newUrl, retryCount: retryCount)
                            return
                        }
                        guard
                            retryCount < 3,
                            url.scheme?.hasPrefix("http") == true
                        else { return }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled, self?.identifier == currentIdentifier else { return }
                        await self?.loadImage(url: url, retryCount: retryCount + 1)
                    }
            }
        }
    }

    private func applyLoadedContainer(_ container: Nuke.ImageContainer, originalUrl: String, animate: Bool) {
        imageView.stopAnimatingGIF()
        if animate {
            UIView.transition(with: imageView, duration: 0.2, options: .transitionCrossDissolve) {
                self.imageView.image = container.image
            }
        } else {
            imageView.image = container.image
        }
        if container.type == .gif, let data = container.data {
            imageView.animate(withGIFData: data)
        }
        loadedOriginalUrl = originalUrl
        hasLoadedCover = true
    }
}
