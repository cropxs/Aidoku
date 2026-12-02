//
//  UINavigationItem.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/15/22.
//

import UIKit

extension UINavigationItem {
    func setTitle(upper: String?, lower: String) {
        let lowerLabel = UILabel()
        lowerLabel.text = lower
        lowerLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        lowerLabel.textAlignment = .center
        lowerLabel.lineBreakMode = .byTruncatingTail
        lowerLabel.sizeToFit()

        var arrangedSubviews: [UIView] = []
        var maxLabelWidth = lowerLabel.bounds.width

        if let upper, !upper.isEmpty {
            let upperLabel = UILabel()
            upperLabel.text = upper
            upperLabel.font = UIFont.systemFont(ofSize: 11)
            upperLabel.textColor = .secondaryLabel
            upperLabel.textAlignment = .center
            upperLabel.lineBreakMode = .byTruncatingTail
            upperLabel.sizeToFit()
            maxLabelWidth = max(maxLabelWidth, upperLabel.bounds.width)
            arrangedSubviews.append(upperLabel)
        }
        arrangedSubviews.append(lowerLabel)

        let stackView = UIStackView(arrangedSubviews: arrangedSubviews)
        stackView.distribution = .fill
        stackView.axis = .vertical
        stackView.alignment = .center
        stackView.spacing = 1
        stackView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stackView.frame = CGRect(x: 0, y: 0, width: max(maxLabelWidth, 40), height: 34)

        self.titleView = stackView
    }
}
