//
//  ReaderSettings.swift
//  Aidoku
//
//  Created by skitty on 8/29/26.
//

struct ReaderSettings: Sendable {
    var keys: [any SettingsDefault] {
        [
            autoScrollPosition,
            upscaleQuality,
            horizontalScrubMode,
            horizontalScrubSpeed,
            verticalScrollMode,
            preloadFullChapter
        ]
    }

    // todo: move reader settings here

    let autoScrollPosition = SettingsKey<AutoScrollPosition>("Reader.autoScrollPosition", default: .right)
    let upscaleQuality = SettingsKey<UpscaleQuality>("Reader.upscaleQuality", default: .fast)
    let horizontalScrubMode = SettingsKey<HorizontalScrubMode>("Reader.horizontalScrubMode", default: .scrollLocked)
    let horizontalScrubSpeed = SettingsKey<HorizontalScrubSpeed>("Reader.horizontalScrubSpeed", default: .standard)
    let verticalScrollMode = SettingsKey<VerticalScrollMode>("Reader.verticalScrollMode", default: .standard)
    let preloadFullChapter = SettingsKey<Bool>("Reader.preloadFullChapter", default: true)
}
