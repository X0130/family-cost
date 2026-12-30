import Foundation

enum InvestmentKind: String, Codable, CaseIterable {
    // These raw values are persisted in both personal and shared positions.
    case gold = "XAU", bitcoin = "BTC", ethereum = "ETH", bnb = "BNB", usdt = "USDT", other = "manual"
    static let quoted = allCases.filter { $0 != .other }
    static let coins = quoted.filter { $0 != .gold }

    var coinID: String? {
        switch self {
        case .bitcoin: return "bitcoin"
        case .ethereum: return "ethereum"
        case .bnb: return "binancecoin"
        case .usdt: return "tether"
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
        case coinGecko = "CoinGecko", coinbase = "Coinbase"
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
    static func fetch<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string:path) else { throw URLError(.badURL) }
        let request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:10)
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
