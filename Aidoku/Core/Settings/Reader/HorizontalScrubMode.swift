//
//  HorizontalScrubMode.swift
//  Aidoku
//
//  Configurable modes for the horizontal progress-scrubbing gesture in the reader.
//

import Foundation

extension ReaderSettings {
    enum HorizontalScrubMode: String, SettingsValue, CaseIterable {
        case highThreshold
        case scrollLocked
        case lowerHalf
        case twoFinger

        var title: String {
            switch self {
                case .highThreshold: NSLocalizedString("HORIZONTAL_SCRUB_MODE_STRICT")
                case .scrollLocked: NSLocalizedString("HORIZONTAL_SCRUB_MODE_SCROLL_LOCKED")
                case .lowerHalf: NSLocalizedString("HORIZONTAL_SCRUB_MODE_LOWER_HALF")
                case .twoFinger: NSLocalizedString("HORIZONTAL_SCRUB_MODE_TWO_FINGER")
            }
        }
    }
}
