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
        verifyCoverage(rows,book:book)
        try await verifyDailyReference()
        try await verifyProgressiveRefresh()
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

    static func verifyCoverage(_ items:[Holding],book:PriceBook) {
        let rows = items.map { LedgerHolding(item:$0,shared:true) }
        let date = Calendar.current.startOfDay(for:Date(timeIntervalSince1970:1700000000)).addingTimeInterval(36000)
        let later = date.addingTimeInterval(65)
        var marks = [String:DayMark]()
        var prices = book
        func report(usd:Bool = false,incomplete:Bool = false,now:Date? = nil) -> PortfolioSummary {
            PortfolioSummary(rows:rows,incomplete:incomplete,currency:PortfolioCurrency(usd:usd,book:prices),
                             marks:marks,now:now ?? later)
        }
        for row in rows { marks[row.markKey] = DayMark(price:100,units:1,at:date) }
        precondition(report().value == 5332158 && report().gain == nil)
        marks[rows[0].markKey]?.record(price:110,units:1,at:later)
        marks[rows[1].markKey]?.record(price:95,units:1,at:later)
        let fullValue = report()
        precondition(!fullValue.partialValue && fullValue.partialGain && fullValue.gain?.count == 2)
        precondition(fullValue.gain?.amount == "+¥5.00" && fullValue.gain?.percent == "+2.50%")
        precondition(report(now:later.addingTimeInterval(86400)).gain == nil)
        prices.ticks["BNB"] = nil
        marks[rows[2].markKey]?.record(price:108,units:1,at:later)
        let partial = report()
        precondition(partial.value == 5332158 - 117740 && partial.partialValue && partial.totals.count == 4)
        precondition(partial.gain?.change == 5 && partial.gain?.count == 2)
        prices.ticks["BTC"] = nil
        precondition(report().gain?.amount == "-¥5.00" && report().gain?.percent == "-5.00%")
        prices.ticks.removeAll()
        precondition(report().value == nil && report().gain == nil)
        prices = book
        prices.fx = nil
        precondition(report().value == nil && report(usd:true).value != nil && report(usd:true).gain == nil)
        prices = book
        marks[rows[3].markKey]?.record(price:100,units:1,at:later)
        marks[rows[4].markKey]?.record(price:100,units:1,at:later)
        let recovered = report()
        precondition(recovered.value == 5332158 && recovered.gain?.change == 13)
        precondition(!recovered.partialGain && recovered.gain?.count == 5 && !recovered.partialValue)
        precondition(report(incomplete:true).partialGain && report(incomplete:true).partialValue)
        let cny = PortfolioCurrency(usd:false,book:book)
        var tiny = DayMark(price:1,units:Decimal(1)/100,at:date)
        tiny.record(price:1,units:tiny.units,at:later)
        precondition(PortfolioGain([tiny],currency:cny)?.amount == "¥0.00")
        tiny.record(price:Decimal(99)/100,units:tiny.units,at:later.addingTimeInterval(60))
        precondition(PortfolioGain([tiny],currency:cny)?.amount == "-¥0.0001")
        precondition(cny.unitPrice(Decimal(12)/100000) != nil)
        print("PASS: partial prices and daily returns, subset rate, first tick, sub-cent, missing FX and recovery")
    }

    static func verifyDailyReference() async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let live = Date().addingTimeInterval(-15)
        let stamp = ISO8601DateFormatter().string(from:live)
        let prices = """
        {"data":{
         "tether":{"id":"518","symbol":"USDT","nameid":"tether","prices":{"USD":"0.9999"}},
         "opengradient":{"id":"182971","symbol":"OPG","nameid":"opengradient","prices":{"USD":"0.141"}},
         "bitcoin":{"id":"90","symbol":"BTC","nameid":"bitcoin","prices":{"USD":"12345.123456789"}},
         "ethereum":{"id":"80","symbol":"ETH","nameid":"ethereum","prices":{"USD":null}},
         "binance-coin":{"id":"999","symbol":"BNB","nameid":"binance-coin","prices":{"USD":"101"}}},
         "meta":{"synced_at":"\(stamp)","vs":["USD"]}}
        """
        let quotes = try decoder.decode(MarketFeed.LorePrices.self,from:Data(prices.utf8))
        precondition(quotes.tick(.ethereum) == nil && quotes.tick(.bnb) == nil)
        precondition(quotes.tick(.bitcoin)?.price == Decimal(string:"12345.123456789"))
        precondition(quotes.tick(.opg)?.feed == .coinLore && quotes.tick(.usdt)?.price == Decimal(string:"0.9999"))
        let result = await MarketFeed.refresh(PriceBook(),needsFX:false,batch:{ nil },direct:{ quotes },
            history:{ nil },primary:{ _ in nil },alternate:{ _ in nil })
        precondition(result.errors == Set(["XAU","BNB","ETH"]) && result.book.ticks["OPG"]?.price == Decimal(string:"0.141"))

        let midnight = Calendar.current.startOfDay(for:Date(timeIntervalSince1970:1700000000))
        let now = midnight.addingTimeInterval(10 * 3600)
        let start = Int(now.timeIntervalSince1970) - 86400
        let tether = Array(repeating:"1",count:48).joined(separator:",")
        let opg = Array(repeating:"0.14",count:48).joined(separator:",")
        let raw = """
        {"start_at":\(start),"interval_seconds":1800,"currency":"usd","period":"24h",
          "data":{"tether":{"id":"518","prices":[\(tether)]},
                  "opengradient":{"id":"182971","prices":[\(opg)]},
                  "bitcoin":{"id":"unrelated","prices":[\(tether)]}}}
        """
        let chart = try decoder.decode(MarketFeed.LoreHistory.self,from:Data(raw.utf8))
        precondition(chart.points(.bitcoin,now:now).isEmpty)
        precondition(chart.points(.usdt,now:now.addingTimeInterval(86400)).isEmpty)
        var book = PriceBook(fx:ReferenceFX(date:"2023-11-14",base:"USD",quote:"CNY",rate:7))
        for kind in [InvestmentKind.usdt,.opg] {
            let tick = MarketTick(symbol:kind.rawValue,currency:"USD",price:quotes.tick(kind)!.price,
                                  updatedAt:now,feed:.coinLore)
            precondition(book.merge(tick,for:kind,now:now))
        }
        let rows = [LedgerHolding(item:Holding(kind:.usdt,units:"10"),shared:true),
                    LedgerHolding(item:Holding(kind:.opg,units:"0.1"),shared:false)]
        let first = DayMark(price:7,units:10,at:now)
        let stored = [rows[0].markKey:first]
        func summary(_ usd:Bool) -> PortfolioSummary {
            PortfolioSummary(rows:rows,incomplete:false,currency:PortfolioCurrency(usd:usd,book:book),marks:stored,now:now)
        }
        precondition(summary(true).gain == nil)
        book.intraday = ["USDT":chart.points(.usdt,now:now),"OPG":chart.points(.opg,now:now)]
        let usd = PortfolioCurrency(usd:true,book:book)
        let cny = PortfolioCurrency(usd:false,book:book)
        let usdtMark = usd.dailyMark(rows[0],stored:first,now:now)!
        let opgMark = usd.dailyMark(rows[1],stored:nil,now:now)!
        precondition(usdtMark.historicalBase == true && usdtMark.anchor == midnight)
        precondition(PortfolioGain([usdtMark],currency:usd)?.amount == "-$0.001")
        precondition(PortfolioGain([opgMark],currency:usd)?.amount == "+$0.0001")
        precondition(summary(true).gain?.amount == "-$0.0009" && summary(false).gain?.amount == "-¥0.0063")
        precondition(!summary(true).partialGain && summary(true).gain?.count == 2)
        precondition(usd.display(summary(true).value!) == "$10.01" && cny.display(summary(false).value!) == "¥70.09")
        precondition(book.total(rows.map(\.item)) == summary(false).value)
        var moved = rows[1].item
        func movement(_ date:Date) -> PositionChange {
            PositionChange(time:Int64(date.timeIntervalSince1970),before:"0.05",after:"0.1",kind:.opg)
        }
        moved.movements = [movement(midnight.addingTimeInterval(70))]
        precondition(book.reference(moved,now:now)?.date == midnight.addingTimeInterval(1800))
        moved.movements = [movement(now.addingTimeInterval(-5))]
        precondition(book.reference(moved,now:now) == nil)
        precondition(moved.updatedMark(nil,price:1,quantity:1,at:now.addingTimeInterval(-45),historical:nil) == nil)
        let adjusted = moved.updatedMark(nil,price:1,quantity:1,at:now,historical:opgMark)
        precondition(adjusted?.result(on:now) == nil)
        var bought = Holding(kind:.opg,units:"2")
        let purchase = now.addingTimeInterval(900)
        bought.movements = [PositionChange(time:Int64(purchase.timeIntervalSince1970),before:"",after:"2",kind:.opg)]
        let cached = DayMark(price:50,units:2,at:now)
        precondition(bought.updatedMark(nil,price:50,quantity:2,at:now,historical:nil) == nil)
        let post = now.addingTimeInterval(1200)
        let clean = bought.updatedMark(cached,price:60,quantity:2,at:post,historical:nil)
        precondition(clean?.anchor == post && clean?.result(on:post) == nil)
        var invalid = cached
        invalid.record(price:60,units:2,at:post)
        precondition(bought.usableMark(invalid) == nil)
        let next = post.addingTimeInterval(60)
        let earned = bought.updatedMark(clean,price:61,quantity:2,at:next,historical:nil)
        precondition(earned?.result(on:next) == 200)
        bought.units = "3"
        bought.movements?.insert(PositionChange(time:Int64(next.timeIntervalSince1970)+10,before:"2",after:"3",kind:.opg),at:0)
        precondition(bought.updatedMark(earned,price:61,quantity:3,at:next,historical:nil) == nil)
        let scaled = bought.updatedMark(earned,price:62,quantity:3,at:next.addingTimeInterval(30),historical:nil)
        precondition(bought.usableMark(scaled)?.result(on:next) == 400 && scaled?.units == 3)
        print("PASS: pre-purchase and pre-adjustment cache rejection, old quantity gains retained")
        precondition(book.reference(rows[0].item,now:now.addingTimeInterval(86400)) == nil)
        var actual = DayMark(price:6,units:10,at:midnight.addingTimeInterval(-900))
        actual.record(price:7,units:10,at:now)
        precondition(usd.dailyMark(rows[0],stored:actual,now:now) == actual)
        let roundTrip = try JSONDecoder().decode(PriceBook.self,from:JSONEncoder().encode(book))
        precondition(roundTrip.reference(rows[0].item,now:now)?.date == midnight)
        book.fx = nil
        precondition(summary(true).gain?.amount == "-$0.0009" && summary(false).gain == nil)
        print("PASS: CoinLore USD identity, USDT and OPG first-tick earnings, intraday changes, CNY isolation and FX outage")
    }

    private actor Updates {
        var events = [Set<String>]()
        func append(_ symbols:Set<String>) { events.append(symbols) }
    }
    static func verifyProgressiveRefresh() async throws {
        let time = Int(Date().timeIntervalSince1970) - 30
        let date = Date(timeIntervalSince1970:TimeInterval(time))
        let json = """
        {"bitcoin":{"usd":40000,"last_updated_at":\(time)},
         "tether":{"usd":0.999,"last_updated_at":\(time)}}
        """
        let batch = try JSONDecoder().decode([String:MarketFeed.CoinPrice].self,from:Data(json.utf8))
        var book = PriceBook()
        book.ticks["USDT"] = batch["tether"]?.tick(for:.usdt)
        book.ticks["BNB"] = MarketTick(symbol:"BNB",currency:"USD",price:420,updatedAt:date)
        let log = Updates()
        let result = await MarketFeed.refresh(book,needsFX:false,batch:{ batch },direct:{ nil },history:{ nil },primary:{ kind in
            guard kind == .ethereum || kind == .usdt else { return nil }
            return MarketTick(symbol:kind.rawValue,currency:"USD",price:kind == .usdt ? 1 : 2000,
                              updatedAt:date.addingTimeInterval(15))
        },alternate:{ _ in nil },onUpdate:{ _,received in await log.append(received) })
        let events = await log.events
        precondition(events.first == Set(["BTC","USDT"]) && events.last == Set(["BTC","USDT","ETH"]))
        precondition(result.errors == Set(["XAU","BNB","OPG"]))
        precondition(result.book.ticks["BNB"]?.price == 420 && result.book.ticks["OPG"] == nil)
        precondition(result.book.ticks["USDT"]?.price == 1 && result.book.ticks["ETH"]?.price == 2000)
        print("PASS: progressive delivery, repeated timestamp retry, cached failure and missing instrument")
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
        precondition(usd.movement(.usdt,since:prior,now:now) == 1)
        precondition(usd.unitPrice(prior.ticks["USDT"]!.price) != usd.unitPrice(book.ticks["USDT"]!.price))
        prior.ticks["USDT"] = previousUSDT("0.99893001")
        precondition(usd.movement(.usdt,since:prior,now:now) == -1)
        prior.ticks["USDT"] = previousUSDT("0.998930001")
        precondition(usd.unitPrice(prior.ticks["USDT"]!.price) == usd.unitPrice(book.ticks["USDT"]!.price))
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
