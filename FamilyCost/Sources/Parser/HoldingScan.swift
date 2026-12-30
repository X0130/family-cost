import Foundation

/// Vision coordinates have their origin at the bottom left. Only read the balance
/// aligned with a ticker, never the second (converted value) or P/L line.
enum HoldingScan {
    struct Line {
        let text: String
        let box: CGRect
    }
    struct Match: Identifiable, Equatable {
        let kind: InvestmentKind
        let units: String
        var id: InvestmentKind { kind }
    }
    private static func number(_ text:String) -> String? {
        guard text.range(of:#"^(?:[0-9]{1,10}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,8})?$"#,
                         options:.regularExpression) != nil else { return nil }
        let plain = text.replacingOccurrences(of:",",with:"")
        guard MarketMath.number(plain) != nil else { return nil }
        return plain
    }
    static func read(_ input:[Line]) -> [Match] {
        let lines = input.prefix(1500).compactMap { line -> Line? in
            let text = line.text.precomposedStringWithCompatibilityMapping.uppercased()
                .trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 90, line.box.height > 0 else { return nil }
            return Line(text:text,box:line.box)
        }
        var found = [InvestmentKind:[String]]()
        for label in lines where label.box.minX < 0.48 {
            let parts = label.text.split(whereSeparator:\.isWhitespace)
            guard let first = parts.first, let kind = InvestmentKind(rawValue:String(first)), kind.coinID != nil else { continue }
            let sameRow = lines.filter {
                $0.box.minX >= 0.42 && $0.box.minX >= label.box.maxX &&
                abs($0.box.midY - label.box.midY) < 0.62 * max(label.box.height,$0.box.height)
            }
            let value:String?
            if parts.count == 2 && label.box.maxX > 0.60 && sameRow.isEmpty {
                value = number(String(parts[1]))
            } else if parts.count == 1, sameRow.count == 1, let amount = sameRow.first {
                value = number(amount.text)
            } else { value = nil }
            if let value { found[kind,default:[]].append(value) }
        }
        // Never guess between two distinct rows for the same ticker.
        return InvestmentKind.coins.compactMap { kind in
            guard let amounts = found[kind], amounts.count == 1, let units = amounts.first else { return nil }
            return Match(kind:kind,units:units)
        }
    }
}

struct HoldingImportLine: Identifiable {
    let kind: InvestmentKind
    let options: [Holding]
    var id: InvestmentKind { kind }
    var units: String
    var chosen: UUID?
    var enabled: Bool

    init(match:HoldingScan.Match, items:[Holding]) {
        kind = match.kind
        units = match.units
        let candidates = items.filter { $0.kind == match.kind }
        options = candidates
        chosen = candidates.count == 1 ? candidates.first?.id : nil
        enabled = candidates.count != 1 || MarketMath.number(candidates[0].units) != MarketMath.number(match.units)
    }
    var original: Holding? { options.first { $0.id == chosen } }
    var unchanged: Bool {
        guard let original else { return false }
        return MarketMath.number(original.units) == MarketMath.number(units)
    }
    var canApply: Bool { (options.isEmpty || original != nil) && MarketMath.number(units) != nil && !unchanged }
    var edit: HoldingEdit? {
        guard enabled && canApply else { return nil }
        var value = original ?? Holding(kind:kind)
        value.units = units.replacingOccurrences(of:",",with:".")
        return HoldingEdit(item:value,original:original)
    }
}
