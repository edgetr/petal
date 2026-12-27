import Foundation

@main
enum UsageTextCheck {
    static func main() {
        let us = Locale(identifier: "en_US")
        let tr = Locale(identifier: "tr_TR")
        for (used, expected) in [(0.0, "0%"), (0.01, "<0.1%"), (0.6, "0.6%"), (29, "29%"), (58, "58%"),
                                 (99.6, "99.6%"), (99.99, ">99.9%"), (100, "100%")] {
            precondition(UsageText.share(used / 100, locale: us) == expected)
        }
        precondition(UsageText.share(1 - 99.6 / 100, locale: us) == "0.4%")
        precondition(UsageText.share(1 - 99.9 / 100, locale: us) == "0.1%")
        precondition(UsageText.share(0.006, locale: tr) == "%0,6")
        precondition(UsageText.spend(0, locale: us) == "$0.00 this month")
        precondition(UsageText.spend(0.004, locale: us) == "Under $0.01 this month")
        precondition(UsageText.spend(0.01, locale: us) == "$0.01 this month")
        precondition(UsageText.spend(12345.67, locale: tr).contains("12.345,67"))
        print("Plan usage and monthly spending passed")
    }
}
