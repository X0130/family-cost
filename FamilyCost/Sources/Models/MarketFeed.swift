import Foundation

// Only public instrument IDs are sent. Requests never contain balances, ledger IDs
// or which of the supported instruments the user holds.
enum MarketFeed {
    static let freshFor: TimeInterval = 300
    static let paprikaIDs: [InvestmentKind: String] = [
        .bitcoin:"btc-bitcoin", .ethereum:"eth-ethereum", .bnb:"bnb-binance-coin",
        .usdt:"usdt-tether", .opg:"opg-opengradient"
    ]
    static let cryptoURL = "https://api.coingecko.com/api/v3/simple/price?ids=" +
        InvestmentKind.coins.compactMap(\.coinID).joined(separator:"%2C") +
        "&vs_currencies=usd&include_last_updated_at=true"

    // The same two public requests are used for every ledger. Check both the
    // slug and numeric ID to avoid a similarly named token, particularly OPG.
    static let loreIDs: [InvestmentKind:(slug:String,id:String)] = [
        .bitcoin:("bitcoin","90"), .ethereum:("ethereum","80"), .bnb:("binance-coin","2710"),
        .usdt:("tether","518"), .opg:("opengradient","182971")
    ]
    static let loreSlugs = InvestmentKind.coins.compactMap { loreIDs[$0]?.slug }.joined(separator:",")
    static let loreURL = "https://api.coinlore.net/api/v2/price/?ids=" + loreSlugs + "&vs=usd"
    static let historyURL = "https://api.coinlore.net/api/v2/sparklines/?ids=" + loreSlugs + "&period=24h"

    // A broken entry in either response must not invalidate the other symbols.
    struct Entry<T:Decodable>: Decodable {
        let value:T?
        init(from decoder:Decoder) throws { value = try? T(from:decoder) }
    }
    struct LorePrices: Decodable {
        struct Metadata: Decodable { let synced_at:Date }
        struct Quote: Decodable {
            let nameid, id, symbol: String
            let prices: [String:String]
        }
        let meta: Metadata
        let data: [String:Entry<Quote>]
        func tick(_ kind:InvestmentKind) -> MarketTick? {
            guard let coin = loreIDs[kind], let item = data[coin.slug]?.value,
                  item.nameid == coin.slug, item.id == coin.id, item.symbol == kind.rawValue,
                  let raw = item.prices["USD"],
                  raw.range(of:#"^[0-9]{1,10}(\.[0-9]{1,20})?$"#,options:.regularExpression) != nil,
                  let price = Decimal(string:raw,locale:Locale(identifier:"en_US_POSIX")) else { return nil }
            return MarketTick(symbol:kind.rawValue,currency:"USD",price:price,updatedAt:meta.synced_at,feed:.coinLore)
        }
    }
    struct LoreHistory: Decodable {
        struct Curve: Decodable {
            let id: String
            let prices: [Decimal?]
        }
        let period, currency: String
        let start_at, interval_seconds: Int
        let data: [String:Entry<Curve>]
        func points(_ kind:InvestmentKind,now:Date) -> [PricePoint] {
            guard period == "24h", currency.lowercased() == "usd", interval_seconds == 1800,
                  let coin = loreIDs[kind], let item = data[coin.slug]?.value,
                  item.id == coin.id, item.prices.count == 48 else { return [] }
            let start = Date(timeIntervalSince1970:TimeInterval(start_at))
            guard start <= now, now.timeIntervalSince(start) < 26*3600 else { return [] }
            return item.prices.enumerated().compactMap { index,price in
                let time = start.addingTimeInterval(TimeInterval(index*interval_seconds))
                guard time <= now, let price, price > 0, price < 1_000_000_000 else { return nil }
                return PricePoint(date:time,price:price)
            }
        }
    }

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
            // Coinbase timestamps may carry nine fractional digits. Normalize
            // them for Foundation versions that only accept milliseconds.
            let stamp = time.replacingOccurrences(of:#"(\.\d{3})\d+Z$"#,with:"$1Z",options:.regularExpression)
            if stamp.contains(".") { parser.formatOptions = [.withInternetDateTime,.withFractionalSeconds] }
            guard kind.coinID != nil, let date = parser.date(from:stamp),
                  price.range(of:#"^[0-9]{1,10}(\.[0-9]{1,18})?$"#,options:.regularExpression) != nil,
                  let usd = Decimal(string:price,locale:Locale(identifier:"en_US_POSIX")), usd > 0 else { return nil }
            return MarketTick(symbol:kind.rawValue,currency:"USD",price:usd,updatedAt:date,feed:.coinbase)
        }
    }

    struct PaprikaTicker: Decodable {
        struct Quote: Decodable { let price: Decimal }
        let id, symbol: String
        let last_updated: Date
        let quotes: [String:Quote]

        func tick(for kind: InvestmentKind) -> MarketTick? {
            guard id == paprikaIDs[kind], symbol == kind.rawValue,
                  let usd = quotes["USD"]?.price, usd > 0 else { return nil }
            return MarketTick(symbol:symbol,currency:"USD",price:usd,updatedAt:last_updated,feed:.coinPaprika)
        }
    }

    static func paprika(_ kind: InvestmentKind) async -> MarketTick? {
        guard !Task.isCancelled, let id = paprikaIDs[kind] else { return nil }
        let ticker = try? await PriceBook.fetch("https://api.coinpaprika.com/v1/tickers/" + id,as:PaprikaTicker.self)
        return ticker?.tick(for:kind)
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

    // Both alternatives quote USD directly. Never treat USDT as one dollar.
    // Keep the newest valid delayed observation if neither source is fresh.
    static func fallback(_ kind: InvestmentKind, cached: MarketTick?,
                         primary: @escaping @Sendable (InvestmentKind) async -> MarketTick?,
                         alternate: @escaping @Sendable (InvestmentKind) async -> MarketTick?) async -> MarketTick? {
        await withTaskGroup(of:MarketTick?.self) { sources in
            sources.addTask { await primary(kind) }
            sources.addTask { await alternate(kind) }
            var newest: MarketTick?
            for await candidate in sources {
                let now = Date()
                guard let candidate, candidate.valid(for:kind,now:now) else { continue }
                if let cached, cached.valid(for:kind,now:now), candidate.updatedAt < cached.updatedAt { continue }
                if let newest, candidate.updatedAt <= newest.updatedAt { continue }
                newest = candidate
                if now.timeIntervalSince(candidate.updatedAt) <= freshFor,
                   candidate.updatedAt > (cached?.updatedAt ?? .distantPast) {
                    sources.cancelAll()
                    break
                }
            }
            return newest
        }
    }

    private enum Response {
        case coins([String:CoinPrice]?)
        case lore(LorePrices?)
        case history(LoreHistory?)
        case instrument(InvestmentKind,MarketTick?)
        case fx(ReferenceFX?)
    }

    // A slow or unavailable product must not hold up a different product's quote.
    static func refresh(_ current: PriceBook, needsFX: Bool,
                        batch: @escaping @Sendable () async -> [String:CoinPrice]? = {
                            try? await PriceBook.fetch(cryptoURL,as:[String:CoinPrice].self,timeout:4)
                        },
                        direct: @escaping @Sendable () async -> LorePrices? = {
                            try? await PriceBook.fetch(loreURL,as:LorePrices.self,timeout:5)
                        },
                        history: @escaping @Sendable () async -> LoreHistory? = {
                            // Space the two calls, and reuse the series between half-hour buckets.
                            do { try await Task.sleep(for:.milliseconds(1100)) } catch { return nil }
                            return try? await PriceBook.fetch(historyURL,as:LoreHistory.self,timeout:5)
                        },
                        primary: @escaping @Sendable (InvestmentKind) async -> MarketTick? = { await individual($0) },
                        alternate: @escaping @Sendable (InvestmentKind) async -> MarketTick? = { await paprika($0) },
                        onUpdate: @Sendable (PriceBook,Set<String>) async -> Void = { _,_ in }) async -> (book:PriceBook, errors:Set<String>) {
        var fresh = current
        var errors = Set(InvestmentKind.quoted.map(\.rawValue))
        if needsFX { errors.insert("汇率") }
        var received = Set<String>()
        await withTaskGroup(of:Response.self) { group in
            group.addTask { .coins(await batch()) }
            group.addTask { .lore(await direct()) }
            if InvestmentKind.coins.contains(where:{ kind in
                guard let last = current.intraday?[kind.rawValue]?.last else { return true }
                return Date().timeIntervalSince(last.date) >= 3600
            }) {
                group.addTask { .history(await history()) }
            }
            group.addTask { .instrument(.gold,await primary(.gold)) }
            if needsFX { group.addTask { .fx(await rates(ifNeeded:true)) } }
            for await response in group {
                guard !Task.isCancelled else { return }
                switch response {
                case .lore(let prices):
                    guard let prices else { continue }
                    for kind in InvestmentKind.coins where fresh.merge(prices.tick(kind),for:kind) {
                        received.insert(kind.rawValue)
                    }
                case .history(let chart):
                    guard let chart else { continue }
                    let now = Date()
                    var series = fresh.intraday ?? [:]
                    for kind in InvestmentKind.coins {
                        let points = chart.points(kind,now:now)
                        guard let last = points.last, last.date >= (series[kind.rawValue]?.last?.date ?? .distantPast) else { continue }
                        series[kind.rawValue] = points
                        // A historical sample can fill a gap but is never a live response.
                        if last.date > (fresh.ticks[kind.rawValue]?.updatedAt ?? .distantPast) {
                            fresh.merge(MarketTick(symbol:kind.rawValue,currency:"USD",price:last.price,
                                                   updatedAt:last.date,feed:.coinLoreHistory),for:kind,now:now)
                        }
                    }
                    fresh.intraday = series
                case .coins(let result):
                    for kind in InvestmentKind.coins {
                        let tick = kind.coinID.flatMap { result?[$0]?.tick(for:kind) }
                        if fresh.merge(tick,for:kind), let tick {
                            received.insert(kind.rawValue)
                            // Repeated snapshots cannot advance a daily comparison.
                            let last = current.ticks[kind.rawValue]?.updatedAt ?? .distantPast
                            if tick.updatedAt > last, Date().timeIntervalSince(tick.updatedAt) <= freshFor { continue }
                        }
                        let cached = fresh.ticks[kind.rawValue]
                        if received.contains(kind.rawValue), let cached,
                           cached.updatedAt > (current.ticks[kind.rawValue]?.updatedAt ?? .distantPast),
                           Date().timeIntervalSince(cached.updatedAt) <= freshFor { continue }
                        group.addTask {
                            let quote = await fallback(kind,cached:cached,primary:primary,alternate:alternate)
                            return .instrument(kind,quote)
                        }
                    }
                    if received.isDisjoint(with:InvestmentKind.coins.map(\.rawValue)) { continue }
                case .instrument(let kind,let tick):
                    guard fresh.merge(tick,for:kind) else { continue }
                    received.insert(kind.rawValue)
                case .fx(let rate):
                    guard let rate, rate.valid, rate.date >= (fresh.fx?.date ?? "") else { continue }
                    fresh.fx = rate
                    received.insert("汇率")
                }
                await onUpdate(fresh,received)
            }
        }
        return (fresh,errors.subtracting(received))
    }
}
