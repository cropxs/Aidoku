//
//  ReaderViewController+QuickModes.swift
//  Aidoku
//
//  Top-right reader menu for switching vertical scroll feel and horizontal progress scrubbing modes.
//

import UIKit

extension ReaderViewController {
    func makeTopBarLeftChapterListItem() -> UIBarButtonItem {
        let chapterListButton = UIButton(type: .system)
        chapterListButton.setImage(
            UIImage(systemName: "list.bullet", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)),
            for: .normal
        )
        chapterListButton.accessibilityLabel = NSLocalizedString("CHAPTER")
        chapterListButton.addTarget(self, action: #selector(openChapterList), for: .touchUpInside)
        return UIBarButtonItem(customView: makeTopBarPillButton(chapterListButton, width: 44))
    }

    func observeReaderQuickModeSettings() {
        addObserver(forName: AppSettings.reader.verticalScrollMode.key) { [weak self] _ in
            self?.handleVerticalScrollModeDidChange()
        }
        addObserver(forName: AppSettings.reader.preloadFullChapter.key) { [weak self] _ in
            self?.handlePreloadFullChapterDidChange()
        }
    }

    func makeTopBarPillButton(_ button: UIButton, width: CGFloat) -> UIView {
        let height: CGFloat = 34
        let container = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.alpha = 0.8
        blur.frame = container.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(blur)
        button.frame = container.bounds
        button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(button)
        container.layer.cornerRadius = height / 2
        container.layer.borderWidth = 0.5
        container.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        container.clipsToBounds = true
        return container
    }

    func makeReaderQuickModeButton() -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(
            UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)),
            for: .normal
        )
        button.showsMenuAsPrimaryAction = true
        return button
    }

    func makeTopBarUnifiedRightPill(
        screenshotButton: UIButton,
        settingsButton: UIButton,
        quickModeButton: UIButton
    ) -> UIView {
        let height: CGFloat = 34
        let edgeInset: CGFloat = 7
        let iconWidth: CGFloat = 38
        let dividerWidth: CGFloat = 0.5
        let settingsWidth = max(ceil(settingsButton.bounds.width), 48)
        let totalWidth = edgeInset + iconWidth + dividerWidth + settingsWidth + dividerWidth + iconWidth + edgeInset

        let container = UIView(frame: CGRect(x: 0, y: 0, width: totalWidth, height: height))
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.alpha = 0.8
        blur.frame = container.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(blur)

        func makeDivider(x: CGFloat) -> UIView {
            let line = UIView(frame: CGRect(x: x, y: (height - 16) / 2, width: dividerWidth, height: 16))
            line.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
            return line
        }

        let divider1X = edgeInset + iconWidth
        let settingsX = divider1X + dividerWidth
        let divider2X = settingsX + settingsWidth
        let quickX = divider2X + dividerWidth

        screenshotButton.frame = CGRect(x: edgeInset, y: 0, width: iconWidth, height: height)
        let divider1 = makeDivider(x: divider1X)
        settingsButton.frame = CGRect(x: settingsX, y: 0, width: settingsWidth, height: height)
        let divider2 = makeDivider(x: divider2X)
        quickModeButton.frame = CGRect(x: quickX, y: 0, width: iconWidth, height: height)

        container.addSubview(screenshotButton)
        container.addSubview(divider1)
        container.addSubview(settingsButton)
        container.addSubview(divider2)
        container.addSubview(quickModeButton)

        container.layer.cornerRadius = height / 2
        container.layer.borderWidth = 0.5
        container.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        container.clipsToBounds = true
        return container
    }

    func readerType(for mode: ReadingMode) -> Reader {
        switch mode {
            case .ltr, .rtl:
                .paged
            case .vertical:
                AppSettings.reader.verticalScrollMode.get() == .standard ? .paged : .scroll
            case .webtoon, .continuous:
                .scroll
        }
    }

    func handleVerticalScrollModeDidChange() {
        guard
            readingMode == .vertical,
            !(reader is ReaderTextViewController),
            !(reader is ReaderPagedTextViewController)
        else {
            return
        }
        let targetType = readerType(for: .vertical)
        let needsSwitch = (targetType == .paged && !(reader is ReaderPagedViewController))
            || (targetType == .scroll && !(reader is ReaderWebtoonViewController))
        guard needsSwitch else { return }
        let restorePage = currentPage
        setReader(targetType)
        reader?.setChapter(chapter, startPage: restorePage)
    }

    func configureReaderQuickModeMenu() {
        readerQuickModeButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else {
                    completion([])
                    return
                }
                var sections: [UIMenuElement] = []

                let isVerticalContext = self.readingMode == .vertical
                    || self.readingMode == .webtoon
                    || self.readingMode == .continuous
                    || self.reader is ReaderTextViewController

                if isVerticalContext {
                    let currentVertical = AppSettings.reader.verticalScrollMode.get()
                    let verticalActions = ReaderSettings.VerticalScrollMode.allCases.map { mode in
                        UIAction(
                            title: mode.title,
                            image: UIImage(systemName: mode.symbolName),
                            state: mode == currentVertical ? .on : .off
                        ) { _ in
                            AppSettings.reader.verticalScrollMode.set(mode)
                            NotificationCenter.default.post(
                                name: NSNotification.Name(AppSettings.reader.verticalScrollMode.key),
                                object: mode.rawValue
                            )
                        }
                    }
                    sections.append(
                        UIMenu(
                            title: NSLocalizedString("VERTICAL_SCROLL_MODE"),
                            options: .displayInline,
                            children: verticalActions
                        )
                    )
                }

                let currentHorizontal = AppSettings.reader.horizontalScrubMode.get()
                let horizontalActions = ReaderSettings.HorizontalScrubMode.allCases.map { mode in
                    UIAction(
                        title: mode.title,
                        image: UIImage(systemName: "hand.draw"),
                        state: mode == currentHorizontal ? .on : .off
                    ) { _ in
                        AppSettings.reader.horizontalScrubMode.set(mode)
                        NotificationCenter.default.post(
                            name: NSNotification.Name(AppSettings.reader.horizontalScrubMode.key),
                            object: mode.rawValue
                        )
                    }
                }
                sections.append(
                    UIMenu(
                        title: NSLocalizedString("HORIZONTAL_SCRUB_MODE"),
                        options: .displayInline,
                        children: horizontalActions
                    )
                )

                let currentSpeed = AppSettings.reader.horizontalScrubSpeed.get()
                let speedActions = ReaderSettings.HorizontalScrubSpeed.allCases.map { speed in
                    UIAction(
                        title: speed.title,
                        state: speed == currentSpeed ? .on : .off
                    ) { _ in
                        AppSettings.reader.horizontalScrubSpeed.set(speed)
                        NotificationCenter.default.post(
                            name: NSNotification.Name(AppSettings.reader.horizontalScrubSpeed.key),
                            object: speed.rawValue
                        )
                    }
                }
                let speedMenu = UIMenu(
                    title: NSLocalizedString("HORIZONTAL_SCRUB_SPEED"),
                    subtitle: currentSpeed.title,
                    image: UIImage(systemName: "speedometer"),
                    children: speedActions
                )

                var utilityChildren: [UIMenuElement] = [speedMenu]
                let isImageReader = !(self.reader is ReaderTextViewController)
                    && !(self.reader is ReaderPagedTextViewController)
                if isImageReader {
                    let preloadEnabled = AppSettings.reader.preloadFullChapter.get()
                    let preloadAction = UIAction(
                        title: NSLocalizedString("PRELOAD_FULL_CHAPTER"),
                        subtitle: NSLocalizedString("PRELOAD_FULL_CHAPTER_SUBTITLE"),
                        image: UIImage(systemName: "bolt.horizontal.circle"),
                        state: preloadEnabled ? .on : .off
                    ) { [weak self] _ in
                        let nextValue = !AppSettings.reader.preloadFullChapter.get()
                        AppSettings.reader.preloadFullChapter.set(nextValue)
                        NotificationCenter.default.post(
                            name: NSNotification.Name(AppSettings.reader.preloadFullChapter.key),
                            object: nextValue
                        )
                        self?.handlePreloadFullChapterDidChange()
                    }
                    utilityChildren.insert(preloadAction, at: 0)
                }

                sections.append(
                    UIMenu(
                        title: "",
                        options: .displayInline,
                        children: utilityChildren
                    )
                )

                completion(sections)
            }
        ])
    }
}
