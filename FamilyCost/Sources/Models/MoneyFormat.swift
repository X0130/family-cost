import Foundation

struct LedgerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum MoneyFormat {
    static var isHidden: Bool { UserDefaults.standard.bool(forKey: "fc_hide_amounts") }

    static func groupedExpression(_ input: String) -> String {
        var text = ""
        var digits = 0
        for c in input.reversed() {
            if c.isNumber {
                if digits > 0 && digits % 3 == 0 { text.append(",") }
                digits += 1
            } else { digits = 0 }
            text.append(c)
        }
        return String(text.reversed())
    }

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


// Input is already filtered to the selected ledger and calendar month.
// Only expense records are consumption. Refunds and transfer fees affect net cost.
struct WidgetTotals {
    private(set) var spent = 0
    private(set) var dailyNet = 0
    private(set) var monthlyNet = 0
    private let day:DateInterval
    init(now:Date,calendar:Calendar = .current) {
        day = calendar.dateInterval(of:.day,for:now) ?? DateInterval(start:calendar.startOfDay(for:now),duration:86400)
    }
    mutating func record(at date:Date,expense:Int,net:Int) {
        monthlyNet += net
        guard date >= day.start, date < day.end else { return }
        spent += expense
        dailyNet += net
    }
}

enum ReceiptTotals {
    static func price(_ text: String) -> String? {
        let value = text.replacingOccurrences(of: ",", with: "")
        guard let range = value.range(of: #"(?<![\d.-])\d{1,7}(?:\.\d{1,2})?(?![\d.])\s*(?:元|CNY|RMB)?\s*$"#, options: .regularExpression) else { return nil }
        let amount = String(value[range].prefix { $0.isNumber || $0 == "." })
        return MoneyFormat.parse(amount) != nil ? amount : nil
    }
    static func total(_ lines: [String]) -> String? {
        for key in ["实付", "应付", "支付金额", "合计", "总计", "TOTAL"] {
            for (i,line) in lines.enumerated() where line.localizedCaseInsensitiveContains(key) && !line.contains("优惠") && !line.contains("折扣") {
                if let amount = price(line) { return amount }
                if i+1 < lines.count, let amount = price(lines[i+1]) { return amount }
            }
        }
        return nil
    }
}

enum ScheduleMath {
    static func matchWindow(around date:Date, calendar c:Calendar = .current) -> DateInterval? {
        let midnight = c.startOfDay(for:date)
        guard let start = c.date(byAdding:.day,value:-3,to:midnight),
              let end = c.date(byAdding:.day,value:4,to:midnight) else { return nil }
        return DateInterval(start:start,end:end)
    }

    static func startOfMonth(_ index:Int, calendar c:Calendar = .current) -> Date? {
        guard (1...119999).contains(index) else { return nil }
        return c.date(from:DateComponents(year:index / 12,month:index % 12 + 1,day:1))
    }

    // Older clients re-encode shared plans without new fields. They preserve the ID.
    static func planID(base: String, first: Int, count: Int?, annualMonth: Int?) -> String {
        base + "_v7p\(first)-\(count ?? 0)" + (annualMonth.map { "_m\($0)" } ?? "")
    }

    static func scheduleFromID(_ id: String) -> (first: Int, count: Int?)? {
        guard let marker = id.range(of: "_v7p") else { return nil }
        let suffix = id[marker.upperBound...].prefix { $0 != "_" }
        let parts = suffix.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let first = Int(parts[0]), let count = Int(parts[1]),
              (1...119999).contains(first), (0...600).contains(count) else { return nil }
        return (first, count == 0 ? nil : count)
    }

    // Calendar months, not elapsed days. January 2026 + one period is February 2026.
    static func monthIndex(_ date: Date, calendar c: Calendar = .current) -> Int {
        c.component(.year, from: date) * 12 + c.component(.month, from: date) - 1
    }

    static func period(in month: Int, first: Int?, count: Int?) -> Int? {
        guard let first else { return count == nil ? 1 : nil } // pre-plan schedules
        guard (1...119999).contains(first), month >= first else { return nil }
        let index = month - first
        if let count, !(1...600).contains(count) || index >= count { return nil }
        return index + 1
    }

    // Inclusive of the day on which automation is enabled. Entries use the
    // scheduled date even when iOS grants background time several days later.
    static func payableDates(since start:Date, through now:Date, first:Int?, count:Int?,
                             day:Int, annualMonth:Int?, calendar c:Calendar = .current) -> [Date] {
        guard start <= now else { return [] }
        let lower = max(first ?? 1,monthIndex(start,calendar:c))
        let upper = monthIndex(now,calendar:c)
        guard lower <= upper else { return [] }
        let today = c.startOfDay(for:start)
        return (lower...upper).compactMap { index in
            guard period(in:index,first:first,count:count) != nil,
                  let month = startOfMonth(index,calendar:c),
                  let value = due(in:month,day:day,annualMonth:annualMonth,calendar:c),
                  value >= today, value <= now else { return nil }
            return value
        }
    }

    static func lastDue(first: Date, count: Int, day: Int, calendar c: Calendar = .current) -> Date? {
        guard (1...600).contains(count), let start = c.dateInterval(of: .month, for: first)?.start,
              let month = c.date(byAdding: .month, value: count - 1, to: start) else { return nil }
        return due(in: month, day: day, annualMonth: nil, calendar: c)
    }

    static func due(in anchor: Date, day: Int, annualMonth: Int?, calendar c: Calendar = .current) -> Date? {
        guard let first = c.dateInterval(of: .month, for: anchor)?.start,
              annualMonth == nil || annualMonth == c.component(.month, from: first),
              let range = c.range(of: .day, in: .month, for: first) else { return nil }
        return c.date(byAdding: .day, value: min(max(day, 1),range.count)-1, to: first)
    }
    static func next(from date: Date, day: Int, annualMonth: Int?, calendar c: Calendar = .current) -> Int {
        let today = c.startOfDay(for: date)
        for offset in 0...12 {
            if let anchor = c.date(byAdding: .month, value: offset, to: today),
               let due = due(in: anchor, day: day, annualMonth: annualMonth, calendar: c), due >= today {
                return c.dateComponents([.day], from: today, to: due).day ?? 366
            }
        }
        return 366
    }
    static func budget(_ completed: [Int]) -> Int? {
        guard completed.count == 3, completed.allSatisfy({ $0 > 0 }) else { return nil }
        let avg = completed.reduce(0,+) / 3
        return ((avg + 999) / 1000) * 1000
    }
    static func unusual(_ value: Int, comparedTo history: [Int]) -> Bool {
        guard history.count == 3, history.filter({ $0 > 0 }).count >= 2 else { return false }
        let mean = history.map { max(0,$0) }.reduce(0,+) / 3
        return value >= mean * 2 && value - mean >= 5000
    }
}

enum MarketMath {
    static func convert(usd: Decimal, rate: Decimal, gold: Bool) -> Decimal {
        let gramsPerTroyOunce = Decimal(311034768) / 10000000
        return gold ? usd * rate / gramsPerTroyOunce : usd * rate
    }
    static func number(_ text: String) -> Decimal? {
        let normalized = text.replacingOccurrences(of:",",with:".")
        guard normalized.range(of:#"^[0-9]{1,10}(\.[0-9]{1,8})?$"#,options:.regularExpression) != nil,
              let value = Decimal(string: normalized,locale:Locale(identifier:"en_US_POSIX")), value > 0 else { return nil }
        return value
    }
    static func adjusted(_ units:String,delta:String,adding:Bool) -> String? {
        guard let initial = number(units), let value = number(delta) else { return nil }
        let next = initial + (adding ? value : -value)
        let result = NSDecimalNumber(decimal:next).stringValue
        return number(result) == nil ? nil : result
    }
    static func cents(_ amount: Decimal) -> Int? {
        guard !amount.isNaN, amount >= 0, amount < 100_000_000_000_000 else { return nil }
        var raw = amount * 100
        var result = Decimal()
        NSDecimalRound(&result,&raw,0,.plain)
        return NSDecimalNumber(decimal:result).intValue
    }
}

struct HoldingTotals {
    private(set) var included = 0
    private(set) var count = 0
    private(set) var missing = false
    init(_ amounts: [Int?]) {
        for amount in amounts {
            guard let value = amount, value >= 0, value <= Int.max / 2 - included else {
                missing = true
                continue
            }
            included += value
            count += 1
        }
    }
}

// Per-position reference in local calendar time. A change in units is not a profit.
struct DayMark: Codable, Equatable {
    var price: Decimal
    var units: Decimal
    var observed: Date
    var anchor: Date
    var change: Decimal = 0
    var capital: Decimal?
    var historicalBase: Bool?
    // The adjustment already processed at a post-change quote, if any.
    var appliedMovement: Int64?

    init(price: Decimal, units: Decimal, at date: Date) {
        self.price = price
        self.units = units
        observed = date
        anchor = date
        capital = price * units
    }

    mutating func record(price next: Decimal, units amount: Decimal, at date: Date, calendar: Calendar = .current) {
        guard date >= observed, next > 0, amount > 0 else { return }
        if !calendar.isDate(date, inSameDayAs:observed) {
            guard let yesterday = calendar.date(byAdding:.day,value:-1,to:date),
                  calendar.isDate(yesterday,inSameDayAs:observed) else {
                self = DayMark(price:next,units:amount,at:date)
                return
            }
            anchor = observed
            historicalBase = nil
            capital = price * units
            change = 0
        }
        if amount > units, let start = capital { capital = start + (amount - units) * next }
        change += (next - price) * units
        price = next
        units = amount
        observed = date
    }

    func result(on day:Date, calendar:Calendar = .current) -> Int? {
        guard observed > anchor, calendar.isDate(observed,inSameDayAs:day),
              let amount = MarketMath.cents(change < 0 ? -change : change) else { return nil }
        return change < 0 ? -amount : amount
    }
}

struct PricePoint: Codable, Equatable {
    let date:Date
    let price:Decimal
    static func merging(_ point:PricePoint,into samples:[PricePoint],calendar:Calendar = .current) -> [PricePoint] {
        guard point.price > 0, point.date >= (samples.last?.date ?? .distantPast) else { return samples }
        var next = samples
        if let last = next.last, calendar.isDate(point.date,inSameDayAs:last.date) { next.removeLast() }
        next.append(point)
        return Array(next.suffix(31))
    }
    static func recent(_ list:[PricePoint],days:Int,now:Date = Date(),calendar:Calendar = .current) -> [PricePoint] {
        guard let start = calendar.date(byAdding:.day,value:1-days,to:calendar.startOfDay(for:now)) else { return [] }
        return list.filter { $0.date >= start && $0.date <= now.addingTimeInterval(60) }
    }
}
