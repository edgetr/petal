import Foundation

/// Settings shows what's used and the chat shows what's left. Don't round a partly used plan to either endpoint.
enum UsageText {
    static func share(_ fraction: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Percent(locale: locale).precision(.fractionLength(0...1))
        if fraction > 0, fraction < 0.001 - Double.ulpOfOne { return "<" + 0.001.formatted(style) }
        if fraction > 0.999 + Double.ulpOfOne, fraction < 1 { return ">" + 0.999.formatted(style) }
        return fraction.formatted(style)
    }

    static func spend(_ dollars: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale)
        let amount = dollars > 0 && dollars < 0.01 ? "Under " + 0.01.formatted(style) : dollars.formatted(style)
        return amount + " this month"
    }
}
