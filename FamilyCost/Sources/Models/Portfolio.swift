import Foundation

enum InvestmentKind: String, Codable, CaseIterable {
    // These raw values are persisted in both personal and shared positions.
    case gold = "XAU", bitcoin = "BTC", ethereum = "ETH", bnb = "BNB", usdt = "USDT", opg = "OPG", other = "manual"
    static let quoted = allCases.filter { $0 != .other }
    static let coins = quoted.filter { $0 != .gold }

    var coinID: String? {
        switch self {
        case .bitcoin: return "bitcoin"
        case .ethereum: return "ethereum"
        case .bnb: return "binancecoin"
        case .usdt: return "tether"
        case .opg: return "opengradient"
        case .gold, .other: return nil
        }
    }
    var label: String {
        switch self { case .gold: return "黄金"; case .other: return "其他"; default: return rawValue }
    }
    var unit: String {
        switch self { case .gold: return "克"; case .other: return "份"; default: return "枚" }
    }
}

struct PositionChange: Codable, Equatable {
    let time: Int64
    let before, after: String
    let kind: InvestmentKind
}

struct Holding: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: InvestmentKind = .gold
    var name = ""
    var units = ""
    var basis = ""
    var manual = ""
    var movements: [PositionChange]?
    var latestMovement: PositionChange? {
        movements?.filter { $0.kind == kind }.max { $0.time < $1.time }
    }
    func usableMark(_ stored:DayMark?) -> DayMark? {
        guard let stored, let event = latestMovement else { return stored }
        let changed = Date(timeIntervalSince1970:TimeInterval(event.time))
        if stored.anchor >= changed || (stored.appliedMovement == event.time && stored.observed >= changed) {
            return stored
        }
        // Keep gains legitimately earned on the old quantity while the first
        // post-adjustment tick is pending. Never carry a pre-purchase baseline.
        guard stored.observed < changed, MarketMath.number(event.before) == stored.units else { return nil }
        return stored
    }

    func updatedMark(_ stored:DayMark?,price:Decimal,quantity:Decimal,at date:Date,historical:DayMark?) -> DayMark? {
        let movement = latestMovement
        if let movement, date.timeIntervalSince1970 < TimeInterval(movement.time) { return nil }
        var mark = usableMark(stored) ?? DayMark(price:price,units:quantity,at:date)
        guard date >= mark.observed else { return nil }
        mark.record(price:price,units:quantity,at:date)
        if mark.anchor == mark.observed, mark.change == 0, let historical, historical.observed == date,
           historical.anchor.timeIntervalSince1970 >= TimeInterval(movement?.time ?? 0) {
            mark = historical
        }
        mark.appliedMovement = movement?.time
        return mark
    }
    func value(_ prices: PriceBook) -> Int? {
        guard let quantity = MarketMath.number(units), let price = kind == .other ? MarketMath.number(manual) : prices.price(kind) else { return nil }
        return MarketMath.cents(quantity * price)
    }
    var cost: Int? { MoneyFormat.parse(basis.replacingOccurrences(of:",",with:".")) }
    var title: String { name.isEmpty ? kind.label : name }
    var valid: Bool {
        guard MarketMath.number(units) != nil, name.count <= 30 else { return false }
        if kind != .other { return basis.isEmpty || cost != nil }
        guard cost != nil else { return false }
        return !name.isEmpty && value(PriceBook()) != nil
    }
}

struct MarketTick: Codable {
    enum Feed: String, Codable {
        case coinGecko = "CoinGecko", coinbase = "Coinbase", coinPaprika = "CoinPaprika"
        case coinLore = "CoinLore", coinLoreHistory = "CoinLore 历史"
    }
    let symbol: String
    let currency: String
    let price: Decimal
    let updatedAt: Date
    // Older data and quotes from Gold API have no feed field.
    var feed: Feed? = nil
    func valid(for kind: InvestmentKind, now: Date) -> Bool {
        kind != .other && symbol == kind.rawValue && currency == "USD" && price > 0 && price < 1_000_000_000 &&
        updatedAt.timeIntervalSince(now) <= 60 && updatedAt.timeIntervalSince1970 > 0
    }
}

struct ReferenceFX: Codable {
    let date: String
    let base: String
    let quote: String
    let rate: Decimal
    var day: Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier:"en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT:0)
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from:date)
    }
    var valid: Bool {
        base == "USD" && quote == "CNY" && rate > 0 && rate < 100 && (day ?? .distantFuture) <= Date().addingTimeInterval(86400)
    }
}

struct PriceBook: Codable {
    var ticks = [String:MarketTick]()
    var fx: ReferenceFX?
    // Optional for pre-existing caches. Points are in USD and contain no account data.
    var intraday: [String:[PricePoint]]?

    func reference(_ item:Holding,now:Date = Date(),calendar:Calendar = .current) -> PricePoint? {
        let key = item.kind.rawValue
        guard item.kind.coinID != nil, let tick = ticks[key], tick.valid(for:item.kind,now:now),
              calendar.isDate(tick.updatedAt,inSameDayAs:now), tick.updatedAt <= now else { return nil }
        let start = calendar.startOfDay(for:now)
        // Don't attribute changes before adding this position or adjusting its size.
        let changed = item.latestMovement?.time ?? 0
        let earliest = max(start,Date(timeIntervalSince1970:TimeInterval(changed)))
        return intraday?[key]?.first {
            $0.date >= earliest && $0.date < tick.updatedAt && $0.price > 0 && $0.price < 1_000_000_000
        }
    }
    @discardableResult
    mutating func merge(_ tick: MarketTick?, for kind: InvestmentKind, now: Date = Date()) -> Bool {
        guard let tick, tick.valid(for:kind,now:now) else { return false }
        if let cached = ticks[kind.rawValue], cached.valid(for:kind,now:now),
           tick.updatedAt < cached.updatedAt { return false }
        ticks[kind.rawValue] = tick
        return true
    }
    func price(_ kind: InvestmentKind) -> Decimal? {
        guard let tick = ticks[kind.rawValue], tick.valid(for:kind,now:Date()), let fx, fx.valid else { return nil }
        return MarketMath.convert(usd:tick.price,rate:fx.rate,gold:kind == .gold)
    }
    func total(_ items: [Holding]) -> Int? {
        guard !items.isEmpty else { return nil }
        var total = 0
        for item in items {
            guard let cents = item.value(self), cents <= Int.max - total else { return nil }
            total += cents
        }
        return total
    }
    static func fetch<T: Decodable>(_ path: String, as type: T.Type, timeout: TimeInterval = 6) async throws -> T {
        guard let url = URL(string:path) else { throw URLError(.badURL) }
        let request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
        let (data,response) = try await URLSession.shared.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 16384 else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type,from:data)
    }
}

struct LedgerHolding: Identifiable {
    let item: Holding
    let shared: Bool
    var id: String { (shared ? "holding_" : "local_") + item.id.uuidString }
    var markKey: String { id + "_" + item.kind.rawValue }
}

struct HoldingEdit {
    let item: Holding
    let original: Holding?
    var remove = false

    func resolve(current: Holding?) throws -> Holding {
        guard current == original, original == nil || item.id == original?.id, !remove || current != nil else {
            throw LedgerError("持仓已变更，请重新打开后核对")
        }
        guard item.valid else { throw LedgerError("请核对持仓数量和成本") }
        var updated = item
        if original == nil && item.movements != nil { return updated }
        if !remove, original?.units != item.units || original?.kind != item.kind {
            let previous = original?.kind == item.kind ? original?.units ?? "" : ""
            let event = PositionChange(time:Int64(Date().timeIntervalSince1970),before:previous,after:item.units,kind:item.kind)
            updated.movements = Array(([event] + (original?.movements ?? [])).prefix(24))
        }
        return updated
    }
    static func apply(_ edits:[Self],to items:[Holding]) throws -> [Holding] {
        var next = items
        for edit in edits {
            let index = next.firstIndex { $0.id == edit.item.id }
            let value = try edit.resolve(current:index.map { next[$0] })
            if let index {
                if edit.remove { next.remove(at:index) } else { next[index] = value }
            } else { next.append(value) }
        }
        return next
    }

    static func move(_ input:Holding,from source:LedgerHolding) throws -> (local:Self, family:Self) {
        // A new ID avoids reusing a synced tombstone. Private movements never enter family sync.
        var destination = input
        destination.id = UUID()
        destination.movements = nil
        if source.shared {
            destination = try Self(item:input,original:source.item).resolve(current:source.item)
            destination.id = UUID()
        }
        let insert = Self(item:destination,original:nil)
        let delete = Self(item:source.item,original:source.item,remove:true)
        return source.shared ? (insert,delete) : (delete,insert)
    }
}

// Currency is a presentation preference. Holdings, accounting totals and historical
// gains keep their original CNY basis even when the portfolio is displayed in USD.
struct PortfolioCurrency {
    let usd: Bool
    let book: PriceBook
    var symbol: String { usd ? "$" : "¥" }
    var code: String { usd ? "USD" : "CNY" }
    func fxStatus(failed:Bool, now:Date = Date()) -> String? {
        guard let fx = book.fx, fx.valid, let day = fx.day else { return "缺少汇率" }
        if failed { return "缓存汇率" }
        return now.timeIntervalSince(day) > 4*86400 ? "汇率较早" : nil
    }
    func quoteStatus(_ kind:InvestmentKind, failed:Set<String>, initial:Bool, now:Date = Date()) -> String? {
        // Manual assets are recorded in yuan. All market instruments are quoted in USD.
        if kind != .other {
            guard let tick = book.ticks[kind.rawValue], tick.valid(for:kind,now:now) else { return "暂无报价" }
            if tick.feed == .coinLoreHistory { return "延迟报价" }
            if initial || failed.contains(kind.rawValue) { return "上次缓存" }
            if now.timeIntervalSince(tick.updatedAt) > MarketFeed.freshFor { return "延迟报价" }
        }
        let needsConversion = kind == .other ? usd : !usd
        return needsConversion ? fxStatus(failed:failed.contains("汇率"),now:now) : nil
    }
    func fromYuan(_ amount: Decimal) -> Decimal? {
        guard usd else { return amount }
        guard let fx = book.fx, fx.valid else { return nil }
        return amount / fx.rate
    }
    // With no FX, never treat a saved CNY mark as dollars. A USD pair can
    // still be measured directly without changing the ledger's CNY history.
    var nativeUSD: Bool { usd && book.fx?.valid != true }
    func dailyMark(_ row:LedgerHolding,stored:DayMark?,now:Date = Date()) -> DayMark? {
        if !nativeUSD, let local = row.item.usableMark(stored), local.result(on:now) != nil { return local }
        guard let base = book.reference(row.item,now:now),
              let quote = book.ticks[row.item.kind.rawValue],
              let units = MarketMath.number(row.item.units) else { return nil }
        let multiplier:Decimal
        if nativeUSD { multiplier = 1 }
        else if let fx = book.fx, fx.valid { multiplier = fx.rate }
        else { return nil }
        var mark = DayMark(price:base.price * multiplier,units:units,at:base.date)
        mark.record(price:quote.price * multiplier,units:units,at:quote.updatedAt)
        mark.historicalBase = true
        return mark.result(on:now) == nil ? nil : mark
    }
    func price(_ kind:InvestmentKind) -> Decimal? {
        guard usd else { return book.price(kind) }
        guard let tick = book.ticks[kind.rawValue], tick.valid(for:kind,now:Date()) else { return nil }
        return MarketMath.convert(usd:tick.price,rate:1,gold:kind == .gold)
    }
    // Compare consecutive, like-for-like quotes only. A source switch, a stale
    // observation or a new exchange rate must not appear as a market move.
    func movement(_ kind:InvestmentKind, since previous:PriceBook, now:Date = Date()) -> Int {
        guard let tick = book.ticks[kind.rawValue], let old = previous.ticks[kind.rawValue],
              tick.feed == old.feed, tick.updatedAt > old.updatedAt,
              now.timeIntervalSince(old.updatedAt) <= MarketFeed.freshFor,
              usd || book.fx?.rate == previous.fx?.rate,
              let value = price(kind), let prior = PortfolioCurrency(usd:usd,book:previous).price(kind) else { return 0 }
        let x = visiblePrice(value), y = visiblePrice(prior)
        return x > y ? 1 : x < y ? -1 : 0
    }
    func value(_ holding:Holding) -> Int? {
        guard usd else { return holding.value(book) }
        let unit = holding.kind == .other ? MarketMath.number(holding.manual).flatMap(fromYuan) : price(holding.kind)
        guard let units = MarketMath.number(holding.units), let unit else { return nil }
        return MarketMath.cents(units * unit)
    }
    func total(_ items:[Holding]) -> Int? {
        let totals = HoldingTotals(items.map(value))
        return items.isEmpty || totals.missing ? nil : totals.included
    }
    func display(_ cents:Int, signed:Bool = false) -> String {
        MoneyFormat.yuan(fromCents:cents,signed:signed).replacingOccurrences(of:"¥",with:symbol)
    }
    private func visiblePrice(_ price:Decimal) -> Decimal {
        if price < Decimal(1)/100_000_000 { return 0 }
        var input = price, rounded = Decimal()
        NSDecimalRound(&rounded,&input,price < 10 ? 8 : 2,.plain)
        return rounded
    }
    func unitPrice(_ price:Decimal) -> String? {
        guard price > 0 else { return nil }
        let shown = visiblePrice(price)
        if shown == 0 { return "<" + symbol + "0.00000001" }
        if shown < 10 { return symbol + shown.formatted(.number.precision(.fractionLength(4...8))) }
        guard let cents = MarketMath.cents(shown) else { return nil }
        return display(cents)
    }
    func gain(_ yuanCents:Int?) -> String {
        guard let yuanCents, let amount = fromYuan(Decimal(yuanCents.magnitude)/100),
              let cents = MarketMath.cents(amount) else { return "—" }
        return display(yuanCents < 0 ? -cents : cents,signed:true)
    }
}

// One comparison for a position or for the subset with usable daily marks.
// Sum unrounded changes so a small holding can still show its direction.
struct PortfolioGain {
    let change: Decimal
    let amount: String
    let percent: String
    let count: Int

    init?(_ marks:[DayMark],currency:PortfolioCurrency) {
        guard !marks.isEmpty else { return nil }
        count = marks.count
        change = marks.reduce(Decimal(0)) { $0 + $1.change }
        let magnitude = change < 0 ? -change : change
        guard let converted = currency.nativeUSD ? magnitude : currency.fromYuan(magnitude),
              let cents = MarketMath.cents(converted) else { return nil }
        if converted > 0, converted < Decimal(1)/1_000_000 {
            amount = (change > 0 ? "涨 <" : "跌 <") + currency.symbol + "0.000001"
        } else if converted > 0, converted < Decimal(1)/100 {
            amount = (change > 0 ? "+" : "-") + currency.symbol + converted.formatted(.number.precision(.fractionLength(2...6)))
        } else {
            amount = currency.display(change < 0 ? -cents : cents,signed:true)
        }
        let capital = marks.compactMap(\.capital)
        let base = capital.reduce(Decimal(0),+)
        if capital.count == count, capital.allSatisfy({ $0 > 0 }), base > 0 {
            let rate = NSDecimalNumber(decimal:change * 100 / base).doubleValue
            if rate == 0 { percent = "0.00%" }
            else if rate.isFinite, abs(rate) >= 0.005 { percent = String(format:"%+.2f%%",rate) }
            else if rate.isFinite, abs(rate) >= 0.00005 { percent = String(format:"%+.4f%%",rate) }
            else { percent = "" }
        } else { percent = "" }
    }
}

// Strict totals remain available to callers that require every price. The
// portfolio UI tracks valuation and performance coverage independently.
struct PortfolioSummary {
    let totals: HoldingTotals
    let gain: PortfolioGain?
    let count: Int
    let incomplete: Bool
    var value: Int? { totals.count == 0 ? nil : totals.included }
    var partialValue: Bool { incomplete || totals.missing }
    var partialGain: Bool { incomplete || (gain?.count ?? 0) < count }

    init(rows:[LedgerHolding],incomplete:Bool,currency:PortfolioCurrency,marks:[String:DayMark],now:Date = Date()) {
        self.incomplete = incomplete
        count = rows.count
        var comparable = [DayMark]()
        let amounts = rows.map { row -> Int? in
            guard let value = currency.value(row.item) else { return nil }
            if let mark = currency.dailyMark(row,stored:marks[row.markKey],now:now) {
                comparable.append(mark)
            }
            return value
        }
        totals = HoldingTotals(amounts)
        gain = PortfolioGain(comparable,currency:currency)
    }
}
