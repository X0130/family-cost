import Foundation

// Only public instrument IDs are sent. Requests never contain balances, ledger IDs
// or which of the supported instruments the user holds.
enum MarketFeed {
    static let cryptoURL = "https://api.coingecko.com/api/v3/simple/price?ids=" +
        InvestmentKind.coins.compactMap(\.coinID).joined(separator:"%2C") +
        "&vs_currencies=usd&include_last_updated_at=true"

    struct CoinPrice: Decodable {
        private struct Quote: Decodable {
            let usd: Decimal
            let last_updated_at: Int64
        }
        private let quote: Quote?

        init(from decoder: Decoder) throws {
            // Isolate missing or malformed entries so one bad quote cannot
            // invalidate all the other assets returned in the same response.
            quote = try? Quote(from:decoder)
        }
        func tick(for kind: InvestmentKind) -> MarketTick? {
            guard let quote, kind.coinID != nil else { return nil }
            return MarketTick(symbol:kind.rawValue,currency:"USD",price:quote.usd,
                              updatedAt:Date(timeIntervalSince1970:TimeInterval(quote.last_updated_at)),
                              feed:.coinGecko)
        }
    }

    struct CoinbaseTrade: Decodable {
        let price: String
        let time: String
        func tick(for kind: InvestmentKind) -> MarketTick? {
            let parser = ISO8601DateFormatter()
            if time.contains(".") { parser.formatOptions = [.withInternetDateTime,.withFractionalSeconds] }
            guard let date = parser.date(from:time), let usd = MarketMath.number(price) else { return nil }
            return MarketTick(symbol:kind.rawValue,currency:"USD",price:usd,updatedAt:date,feed:.coinbase)
        }
    }

    static func individual(_ kind: InvestmentKind) async -> MarketTick? {
        guard !Task.isCancelled else { return nil }
        switch kind {
        case .gold, .bitcoin, .ethereum:
            return try? await PriceBook.fetch("https://api.gold-api.com/price/" + kind.rawValue,as:MarketTick.self)
        case .bnb, .usdt, .opg:
            let url = "https://api.exchange.coinbase.com/products/" + kind.rawValue + "-USD/ticker"
            let trade = try? await PriceBook.fetch(url,as:CoinbaseTrade.self)
            return trade?.tick(for:kind)
        case .other: return nil
        }
    }

    static func rates(ifNeeded: Bool) async -> ReferenceFX? {
        guard ifNeeded else { return nil }
        return try? await PriceBook.fetch("https://api.frankfurter.dev/v2/rate/USD/CNY",as:ReferenceFX.self)
    }

    static func refresh(_ current: PriceBook, needsFX: Bool) async -> (book:PriceBook, errors:Set<String>) {
        async let fx = rates(ifNeeded:needsFX)
        async let gold = individual(.gold)
        let batch = try? await PriceBook.fetch(cryptoURL,as:[String:CoinPrice].self)
        var fresh = current
        var errors = Set<String>()
        await withTaskGroup(of:(InvestmentKind, MarketTick?).self) { group in
            for kind in InvestmentKind.coins {
                let tick = kind.coinID.flatMap { batch?[$0]?.tick(for:kind) }
                if fresh.merge(tick,for:kind), let tick, Date().timeIntervalSince(tick.updatedAt) <= 300 { continue }
                guard !Task.isCancelled else { return }
                group.addTask { (kind, await individual(kind)) }
            }
            for await (kind, tick) in group {
                if !fresh.merge(tick,for:kind) { errors.insert(kind.rawValue) }
            }
        }
        let goldTick = await gold
        if !fresh.merge(goldTick,for:.gold) { errors.insert(InvestmentKind.gold.rawValue) }
        if needsFX {
            if let rate = await fx, rate.valid, rate.date >= (fresh.fx?.date ?? "") {
                fresh.fx = rate
            } else { errors.insert("汇率") }
        }
        return (fresh,errors)
    }
}
