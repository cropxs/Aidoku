//
//  DownsampleProcessor.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/17/22.
//

import Nuke
import UIKit

struct DownsampleProcessor: ImageProcessing {
    private let size: CGSize
    private let scaleFactor: CGFloat

    @MainActor
    init(size: CGSize) {
        self.size = size
        self.scaleFactor = UIScreen.main.scale
    }

    @MainActor
    init(width: CGFloat) {
        self.size = CGSize(width: width, height: CGFloat.infinity)
        self.scaleFactor = UIScreen.main.scale
    }

    init(width: CGFloat, scaleFactor: CGFloat) {
        self.size = CGSize(width: width, height: CGFloat.infinity)
        self.scaleFactor = scaleFactor
    }

    var identifier: String {
        "com.github.Aidoku/Aidoku/downsample?s=\(size)&sf=\(scaleFactor)"
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard image.size.width > 0, image.size.height > 0 else { return image }
        guard size.width > 0, size.height > 0 else { return image.preparingForDisplay() ?? image }

        let scaleHor = size.width / image.size.width
        let scaleVert = size.height / image.size.height
        let scale = min(scaleHor, scaleVert)

        if scale >= 1 {
            return image.preparingForDisplay() ?? image
        }

        let targetSize = CGSize(
            width: max(1, round(image.size.width * scale)),
            height: max(1, round(image.size.height * scale))
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = scaleFactor
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.preparingForDisplay() ?? rendered
    }
}
