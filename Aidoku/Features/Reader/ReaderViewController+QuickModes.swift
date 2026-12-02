//
//  ReaderViewController+QuickModes.swift
//  Aidoku
//
//  Top-right reader menu for switching vertical scroll feel and horizontal progress scrubbing modes.
//

import UIKit

extension ReaderViewController {
    func makeReaderQuickModeButton() -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(
            UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)),
            for: .normal
        )
        button.showsMenuAsPrimaryAction = true
        return button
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
