import Foundation

@main
struct PortfolioSelfVerify {
    static func main() throws {
        precondition(InvestmentKind.quoted.map(\.rawValue) == ["XAU","BTC","ETH","BNB","USDT"])
        precondition(InvestmentKind.coins.allSatisfy { $0.unit == "枚" })
        precondition(InvestmentKind.gold.unit == "克" && InvestmentKind.other.unit == "份")
        let json = """
        {"bitcoin":{"usd":50000,"last_updated_at":1700000000},
         "ethereum":{"usd":2500,"last_updated_at":1700000000},
         "binancecoin":{"usd":420.50,"last_updated_at":1700000000},
         "tether":{"usd":0.9992,"last_updated_at":1700000000}}
        """
        let decoder = JSONDecoder()
        let batch = try decoder.decode([String:MarketFeed.CoinPrice].self,from:Data(json.utf8))
        let now = Date(timeIntervalSince1970:1700000000)
        var book = PriceBook(fx:ReferenceFX(date:"2023-11-14",base:"USD",quote:"CNY",rate:7))
        let expected: [InvestmentKind:(String,Int)] = [
            .bitcoin:("0.12345678",4320987), .ethereum:("0.5",875000),
            .bnb:("0.4",117740), .usdt:("25",17486)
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
        precondition(book.total(rows) == 5331213)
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
        book.ticks["BNB"] = nil
        precondition(book.total(rows) == nil && HoldingTotals(rows.map { $0.value(book) }).missing)
        print("PASS: BTC ETH BNB USDT conversion, precision, quote fallback, cache, scope keys and legacy holdings")
    }
}
