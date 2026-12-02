//
//  ReaderViewController+QuickModes.swift
//  Aidoku
//
//  Top-right reader menu for switching vertical scroll feel and horizontal progress scrubbing modes.
//

import SwiftUI
import UIKit

extension ReaderViewController {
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
        let iconWidth: CGFloat = 34
        let dividerWidth: CGFloat = 0.5
        let settingsWidth = max(ceil(settingsButton.bounds.width), 42)
        let totalWidth = iconWidth + dividerWidth + settingsWidth + dividerWidth + iconWidth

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

        screenshotButton.frame = CGRect(x: 0, y: 0, width: iconWidth, height: height)
        let divider1 = makeDivider(x: iconWidth)
        settingsButton.frame = CGRect(x: iconWidth + dividerWidth, y: 0, width: settingsWidth, height: height)
        let divider2 = makeDivider(x: iconWidth + dividerWidth + settingsWidth)
        quickModeButton.frame = CGRect(
            x: iconWidth + dividerWidth + settingsWidth + dividerWidth,
            y: 0,
            width: iconWidth,
            height: height
        )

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

    @objc func openLongScreenshot() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()

        guard
            !(reader is ReaderTextViewController),
            !(reader is ReaderPagedTextViewController),
            !pages.isEmpty,
            pages.contains(where: { $0.type == .imagePage && !$0.isTextPage })
        else {
            let alert = UIAlertController(
                title: NSLocalizedString("LONG_SCREENSHOT"),
                message: NSLocalizedString("LONG_SCREENSHOT_NO_IMAGE_PAGES"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK"), style: .cancel))
            present(alert, animated: true)
            return
        }

        let backgroundMode = UserDefaults.standard.string(forKey: "Reader.backgroundColor")
        let bgColor: UIColor = switch backgroundMode {
            case "system", "auto":
                .systemBackground
            case "white":
                .white
            default:
                .black
        }

        let controller = UIHostingController(
            rootView: ReaderLongScreenshotView(
                pages: pages,
                initialPage: currentPage,
                source: source,
                temporaryPageStore: temporaryPageStore,
                readerBackgroundColor: bgColor
            )
        )
        present(controller, animated: true)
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

                completion(sections)
            }
        ])
    }
}
