import Foundation

struct LedgerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum MoneyFormat {
    static var isHidden: Bool { UserDefaults.standard.bool(forKey: "fc_hide_amounts") }

    static func expressionCents(_ text: String) -> Int? {
        let input = text.replacingOccurrences(of: ",", with: ".")
        let terms = input.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "+" || $0 == "-" })
        guard let first = terms.first, var result = parse(String(first)) else { return nil }
        let operators = input.filter { $0 == "+" || $0 == "-" }
        for (op, term) in zip(operators, terms.dropFirst()) {
            guard let value = parse(String(term)) else { return nil }
            result += op == "+" ? value : -value
            guard abs(result) < 1_000_000_000_000 else { return nil }
        }
        return result
    }

    static func parse(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]{1,10}([.][0-9]{0,2})?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return NSDecimalNumber(decimal: amount * 100).intValue
    }
    static func yuan(fromCents cents: Int, signed: Bool = false) -> String {
        let absVal = Double(abs(cents)) / 100.0
        let formatted = String(format: "%.2f", absVal)
        if cents < 0 {
            return "-¥\(formatted)"
        }
        return signed && cents > 0 ? "+¥\(formatted)" : "¥\(formatted)"
    }

    static func display(_ cents: Int, hidden: Bool, signed: Bool = false) -> String {
        hidden ? "¥****" : yuan(fromCents: cents, signed: signed)
    }
}
