import CoreGraphics
import Foundation

// Small comparisons, in a file of their own with nothing but Foundation: the pure checks compile it too.

extension StringProtocol {
    /// Whether `text` is in this one, in any case, the same in every language: in Turkish, `localizedCaseInsensitiveContains`
    /// takes "I" and "i" for two letters, and "insta" wouldn't find Instagram.
    func holds(_ text: some StringProtocol) -> Bool { range(of: text, options: .caseInsensitive) != nil }
}

extension CGRect {
    /// Two frames within `tolerance` points of each other on every side and size.
    func equalTo(_ other: CGRect, within tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) < tolerance && abs(minY - other.minY) < tolerance
            && abs(width - other.width) < tolerance && abs(height - other.height) < tolerance
    }
}
