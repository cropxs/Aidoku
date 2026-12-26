//
//  HorizontalScrubSpeed.swift
//  Aidoku
//
//  Configurable sensitivity / speed presets for horizontal progress scrubbing in the reader.
//

import CoreGraphics
import Foundation

extension ReaderSettings {
    enum HorizontalScrubSpeed: String, SettingsValue, CaseIterable {
        case slow
        case standard
        case fast
        case veryFast

        var multiplier: CGFloat {
            switch self {
                case .slow: 0.6
                case .standard: 1
                case .fast: 1.5
                case .veryFast: 2.2
            }
        }

        var title: String {
            switch self {
                case .slow: NSLocalizedString("HORIZONTAL_SCRUB_SPEED_SLOW")
                case .standard: NSLocalizedString("HORIZONTAL_SCRUB_SPEED_STANDARD")
                case .fast: NSLocalizedString("HORIZONTAL_SCRUB_SPEED_FAST")
                case .veryFast: NSLocalizedString("HORIZONTAL_SCRUB_SPEED_VERY_FAST")
            }
        }
    }
}
