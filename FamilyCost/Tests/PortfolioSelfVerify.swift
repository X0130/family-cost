import Foundation

@main
struct PortfolioSelfVerify {
    static func main() async throws {
        precondition(InvestmentKind.quoted.map(\.rawValue) == ["XAU","BTC","ETH","BNB","USDT","OPG"])
        precondition(InvestmentKind.coins.allSatisfy { $0.unit == "枚" })
        precondition(InvestmentKind.gold.unit == "克" && InvestmentKind.other.unit == "份")
        let json = """
        {"bitcoin":{"usd":50000,"last_updated_at":1700000000},
         "ethereum":{"usd":2500,"last_updated_at":1700000000},
         "binancecoin":{"usd":420.50,"last_updated_at":1700000000},
         "tether":{"usd":0.9992,"last_updated_at":1700000000},
         "opengradient":{"usd":0.135,"last_updated_at":1700000000}}
        """
        let decoder = JSONDecoder()
        let batch = try decoder.decode([String:MarketFeed.CoinPrice].self,from:Data(json.utf8))
        let now = Date(timeIntervalSince1970:1700000000)
        var book = PriceBook(fx:ReferenceFX(date:"2023-11-14",base:"USD",quote:"CNY",rate:7))
        let expected: [InvestmentKind:(String,Int)] = [
            .bitcoin:("0.12345678",4320987), .ethereum:("0.5",875000),
            .bnb:("0.4",117740), .usdt:("25",17486), .opg:("10",945)
        ]
        var rows = [Holding]()
        for kind in InvestmentKind.coins {
            let id = kind.coinID!
            precondition(MarketFeed.cryptoURL.contains(id))
            let tick = batch[id]?.tick(for:kind)
            precondition(book.merge(tick,for:kind,now:now))
            let (units,cents) = expected[kind]!
            let holding = Holding(kind:kind,units:units)
            precondition(holding.valid && holding.value(book) == cents)
            precondition(Holding(kind:kind,units:"0.00000001").valid)
            precondition(!Holding(kind:kind,units:"0.000000001").valid)
            let personal = LedgerHolding(item:holding,shared:false)
            let shared = LedgerHolding(item:holding,shared:true)
            precondition(personal.markKey != shared.markKey && shared.markKey.hasSuffix("_"+kind.rawValue))
            rows.append(holding)
        }
        precondition(book.total(rows) == 5332158)
        let usd = PortfolioCurrency(usd:true,book:book)
        precondition(usd.value(rows[0]) == 617284)
        precondition(usd.value(rows[4]) == 135)
        precondition(usd.gain(-700) == "-$1.00")
        precondition(usd.value(Holding(kind:.other,name:"Private",units:"3",basis:"10",manual:"7")) == 300)
        precondition(PortfolioCurrency(usd:false,book:book).total(rows) == book.total(rows))
        var noFX = book
        noFX.fx = nil
        precondition(PortfolioCurrency(usd:true,book:noFX).value(rows[1]) == 125000)
        precondition(PortfolioCurrency(usd:true,book:noFX).gain(700) == "—")
        try verifyHoldingImport(rows)
        let encoded = try JSONEncoder().encode(rows)
        let restored = try decoder.decode([Holding].self,from:encoded)
        precondition(restored == rows)
        let cached = try decoder.decode(PriceBook.self,from:JSONEncoder().encode(book))
        precondition(cached.total(restored) == book.total(rows))
        let legacy = try decoder.decode(MarketTick.self,from:Data(#"{"symbol":"XAU","currency":"USD","price":3110.34768,"updatedAt":0}"#.utf8))
        precondition(legacy.feed == nil && book.merge(legacy,for:.gold,now:now))
        precondition(Holding(kind:.gold,units:"1").value(book) == 70000)
        precondition(Holding(kind:.other,name:"Fund",units:"2",basis:"10",manual:"6").value(book) == 1200)
        let before = book.price(.usdt)
        let old = MarketTick(symbol:"USDT",currency:"USD",price:1,updatedAt:now.addingTimeInterval(-1))
        precondition(!book.merge(old,for:.usdt,now:now))
        precondition(!book.merge(book.ticks["ETH"],for:.usdt,now:now))
        precondition(!book.merge(nil,for:.usdt,now:now))
        precondition(book.price(.usdt) == before)
        let partial = try decoder.decode([String:MarketFeed.CoinPrice].self,from:Data(json.replacingOccurrences(of:"420.50",with:"null").utf8))
        precondition(partial["binancecoin"]?.tick(for:.bnb) == nil && partial["tether"]?.tick(for:.usdt) != nil)
        let trade = MarketFeed.CoinbaseTrade(price:"0.99896",time:"2023-11-14T22:13:21.595774216Z")
        precondition(book.merge(trade.tick(for:.usdt),for:.usdt,now:now))
        precondition(book.price(.usdt) == Decimal(string:"6.99272"))
        try await verifyAlternates()
        book.ticks["BNB"] = nil
        precondition(book.total(rows) == nil && HoldingTotals(rows.map { $0.value(book) }).missing)
        print("PASS: BTC ETH BNB USDT OPG, USD display, CNY valuation, quote fallback, cache and legacy holdings")
    }

    static func verifyAlternates() async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let now = Date()
        let ids:[InvestmentKind:String] = [.bnb:"bnb-binance-coin", .usdt:"usdt-tether", .opg:"opg-opengradient"]
        precondition(Set(MarketFeed.paprikaIDs.keys) == Set(InvestmentKind.coins))
        var book = PriceBook(fx:ReferenceFX(date:"2023-11-14",base:"USD",quote:"CNY",rate:7))
        for (kind,id) in ids {
            let price = kind == .usdt ? "0.99893" : kind == .opg ? "0.14259026621091703" : "467.44"
            let body = """
            {"id":"\(id)","symbol":"\(kind.rawValue)","last_updated":"\(ISO8601DateFormatter().string(from:now))",
             "quotes":{"USD":{"price":\(price)}}}
            """
            let payload = try decoder.decode(MarketFeed.PaprikaTicker.self,from:Data(body.utf8))
            let delayed = MarketTick(symbol:kind.rawValue,currency:"USD",price:8,updatedAt:now.addingTimeInterval(-601))
            let tick = await MarketFeed.fallback(kind,cached:nil,primary:{ _ in delayed },
                                                alternate:{ payload.tick(for:$0) })
            precondition(tick?.feed == .coinPaprika && tick?.price == Decimal(string:price))
            precondition(book.merge(tick,for:kind))
            precondition(payload.tick(for:.bitcoin) == nil)
            let stale = await MarketFeed.fallback(kind,cached:tick,primary:{ _ in delayed },alternate:{ _ in nil })
            precondition(stale == nil && !book.merge(stale,for:kind))
        }
        let holdings = [Holding(kind:.usdt,units:"100"), Holding(kind:.opg,units:"10"), Holding(kind:.bnb,units:"1")]
        precondition(PortfolioCurrency(usd:true,book:book).total(holdings) == 9989 + 143 + 46744)
        precondition(book.total(holdings) == 69925 + 998 + 327208)
        let restored = try JSONDecoder().decode(PriceBook.self,from:JSONEncoder().encode(book))
        precondition(restored.total(holdings) == book.total(holdings))
        var prior = book
        func previousUSDT(_ value:String) -> MarketTick {
            MarketTick(symbol:"USDT",currency:"USD",price:Decimal(string:value)!,
                       updatedAt:now.addingTimeInterval(-70),feed:.coinPaprika)
        }
        prior.ticks["USDT"] = previousUSDT("1")
        let usd = PortfolioCurrency(usd:true,book:book)
        let cny = PortfolioCurrency(usd:false,book:book)
        precondition(usd.quoteStatus(.bnb,failed:["汇率"],initial:false,now:now) == nil)
        precondition(cny.quoteStatus(.bnb,failed:["汇率"],initial:false,now:now) == "缓存汇率")
        precondition(usd.quoteStatus(.other,failed:["汇率"],initial:false,now:now) == "缓存汇率")
        precondition(cny.quoteStatus(.other,failed:["汇率"],initial:false,now:now) == nil)
        let direct = PortfolioCurrency(usd:true,book:PriceBook(ticks:book.ticks))
        precondition(direct.quoteStatus(.opg,failed:["汇率"],initial:false,now:now) == nil)
        precondition(direct.fxStatus(failed:true) == "缺少汇率")
        precondition(direct.quoteStatus(.opg,failed:["OPG"],initial:false,now:now) == "上次缓存")
        precondition(direct.quoteStatus(.opg,failed:[],initial:false,now:now.addingTimeInterval(301)) == "延迟报价")
        precondition(usd.movement(.usdt,since:prior,now:now) == -1)
        prior.ticks["USDT"] = previousUSDT("0.99891")
        precondition(usd.movement(.usdt,since:prior,now:now) == 0)
        prior.ticks["USDT"] = previousUSDT("0.99873")
        precondition(usd.movement(.usdt,since:prior,now:now) == 1)
        prior.ticks["USDT"]?.feed = .coinbase
        precondition(usd.movement(.usdt,since:prior,now:now) == 0)
        let opg = MarketFeed.CoinbaseTrade(price:"0.142150000",time:"2026-04-21T00:00:00.453371176Z")
        precondition(opg.tick(for:.opg)?.price == Decimal(string:"0.14215"))
        let wrong = MarketFeed.PaprikaTicker(id:"another-opg",symbol:"OPG",last_updated:now,quotes:["USD":.init(price:500)])
        precondition(wrong.tick(for:.opg) == nil)
        let invalid = MarketTick(symbol:"BNB",currency:"USD",price:10,updatedAt:now.addingTimeInterval(300))
        let missing = await MarketFeed.fallback(.bnb,cached:nil,primary:{ _ in invalid },alternate:{ _ in nil })
        precondition(missing == nil)
        print("PASS: independent USD feeds, delayed and missing quotes, identity and timestamp validation")
    }
}
