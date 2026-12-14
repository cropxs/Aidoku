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

    private static let maxTexturePixels: CGFloat = 8192

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard image.size.width > 0, image.size.height > 0 else { return image }
        guard size.width > 0, size.height > 0 else { return image.preparingForDisplay() ?? image }

        let imageScale = max(image.scale, 1)
        let srcPixelWidth = image.size.width * imageScale
        let srcPixelHeight = image.size.height * imageScale
        guard srcPixelWidth > 0, srcPixelHeight > 0 else { return image }

        let targetMaxPixelWidth = size.width.isFinite
            ? min(size.width * scaleFactor, Self.maxTexturePixels)
            : Self.maxTexturePixels
        let targetMaxPixelHeight = size.height.isFinite
            ? min(size.height * scaleFactor, Self.maxTexturePixels)
            : Self.maxTexturePixels

        let scaleHor = targetMaxPixelWidth / srcPixelWidth
        let scaleVert = targetMaxPixelHeight / srcPixelHeight
        let scale = min(scaleHor, scaleVert)

        if scale >= 1 {
            if srcPixelWidth * srcPixelHeight <= 16_000_000 {
                return image.preparingForDisplay() ?? image
            }
            return image
        }

        let targetPixelSize = CGSize(
            width: max(1, floor(srcPixelWidth * scale)),
            height: max(1, floor(srcPixelHeight * scale))
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetPixelSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetPixelSize))
        }
        guard rendered.cgImage != nil else { return image }
        return rendered.preparingForDisplay() ?? rendered
    }
}
