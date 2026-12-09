//
//  ASViewLayout.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/6/18.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

enum ASViewLayout: Equatable {
    case fixedHeight(CGFloat)
    case fixedWidth(CGFloat)
    case fixedSize(CGSize)
    case autoLayout
    
    static func == (lhs: ASViewLayout, rhs: ASViewLayout) -> Bool {
        switch (lhs, rhs) {
        case (.fixedHeight(let lhsHeight), .fixedHeight(let rhsHeight)):
            return lhsHeight == rhsHeight
        case (.fixedWidth(let lhsWidth), .fixedWidth(let rhsWidth)):
            return lhsWidth == rhsWidth
        case (.fixedSize(let lhsSize), .fixedSize(let rhsSize)):
            return lhsSize == rhsSize
        case (.autoLayout, .autoLayout):
            return true
        default:
            return false
        }
    }
}
