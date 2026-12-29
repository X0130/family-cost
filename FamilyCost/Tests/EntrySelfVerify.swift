import Foundation

@main
struct EntrySelfVerify {
    static func main() throws {
        var local = Calendar(identifier:.gregorian)
        local.timeZone = TimeZone(secondsFromGMT:28800)!
        let evening = local.date(from:DateComponents(year:2026,month:12,day:28,hour:23,minute:59))!
        let morning = evening.addingTimeInterval(120)
        var mark = DayMark(price:600,units:10,at:evening)
        precondition(mark.result(on:evening,calendar:local) == nil)
        mark.record(price:610,units:10,at:morning,calendar:local)
        precondition(mark.result(on:morning,calendar:local) == 10000)
        mark.record(price:610,units:12,at:morning,calendar:local)
        precondition(mark.result(on:morning,calendar:local) == 10000)
        precondition(mark.capital == 7220)
        mark.record(price:600,units:12,at:morning.addingTimeInterval(60),calendar:local)
        precondition(mark.result(on:morning,calendar:local) == -2000)
        precondition(mark.result(on:morning.addingTimeInterval(86400),calendar:local) == nil)
        mark.record(price:650,units:12,at:morning.addingTimeInterval(172800),calendar:local)
        precondition(mark.result(on:morning.addingTimeInterval(172800),calendar:local) == nil)
        precondition(MarketMath.adjusted("1.2",delta:"0.03",adding:true) == "1.23")
        precondition(MarketMath.adjusted("1",delta:"0.00000001",adding:false) == "0.99999999")
        precondition(MarketMath.adjusted("10",delta:"10",adding:false) == nil)
        precondition(MarketMath.adjusted("10",delta:"11",adding:false) == nil)
        precondition(MarketMath.adjusted("1",delta:"-1",adding:true) == nil)
        let points = PricePoint.merging(PricePoint(date:morning,price:610),into:[PricePoint(date:evening,price:600)],calendar:local)
        let latest = PricePoint.merging(PricePoint(date:morning.addingTimeInterval(60),price:611),into:points,calendar:local)
        precondition(latest.count == 2 && latest.last?.price == 611)
        precondition(PricePoint.recent(latest,days:7,now:morning.addingTimeInterval(86400*6),calendar:local).count == 1)
        precondition(PricePoint.recent(latest,days:30,now:morning.addingTimeInterval(86400*6),calendar:local).count == 2)
        let totals = HoldingTotals([700000, nil, 4320987])
        precondition(totals.included == 5020987 && totals.missing)
        precondition(HoldingTotals([]).included == 0 && !HoldingTotals([]).missing)
        precondition(HoldingTotals([Int.max, 3200]).included == 3200)
        let gold = MarketMath.convert(usd:Decimal(311034768) / 100000,rate:7,gold:true)
        precondition(MarketMath.cents(gold * 10) == 700000)
        let bitcoin = MarketMath.convert(usd:50000,rate:7,gold:false)
        precondition(MarketMath.cents(bitcoin * MarketMath.number("0.00000001")!) == 0)
        precondition(MarketMath.cents(bitcoin * MarketMath.number("0.12345678")!) == 4320987)
        precondition(MarketMath.cents(Decimal(1005) / 1000) == 101)
        precondition(MarketMath.cents(-1) == nil)
        precondition(MarketMath.cents(100_000_000_000_000) == nil)
        for invalid in ["-1", "0", "1e5", "0.000000001","NaN",""] {
            precondition(MarketMath.number(invalid) == nil)
        }
        let now = Date(timeIntervalSince1970: 1800000000)
        for words in ["我今天给宠物洗澡话费了45元","我今天给宠物洗澡花费了四十五元。","我今天给宠物洗澡，花了 45 元"] {
            let bath = try SpokenLedger.parse(words,now:now)
            precondition(bath.0 == 4500 && bath.1 == "宠物洗澡" && bath.2 == now && !bath.3)
            precondition(SpokenLedger.category(bath.1) == "pets.groom")
        }
        let fee = try SpokenLedger.parse("今天充手机话费五十元",now:now)
        precondition(fee.0 == 5000 && SpokenLedger.category(fee.1) == "telecom")
        let spokenDecimal = try SpokenLedger.parse("今天打车二十二块五",now:now)
        precondition(spokenDecimal.0 == 2250)
        let cents = try SpokenLedger.parse("宠物四十五元五角",now:now)
        precondition(cents.0 == 4550 && cents.1 == "宠物")
        precondition(SpokenLedger.handsFreeCandidate("我今天给宠物洗澡话费了45元",confidence:0.92))
        precondition(!SpokenLedger.handsFreeCandidate("我今天给宠物洗澡话费了45元",confidence:0.30))
        for phrase in ["宠物洗澡45","我没花45元","早餐15元，打车25元","明天早餐20元","打车大概20元","退了咖啡18元","咖啡19元？"] {
            precondition(!SpokenLedger.handsFreeCandidate(phrase,confidence:1))
        }
        let coffee = try SpokenLedger.parse("咖啡十八点五元",now:now)
        precondition(coffee.0 == 1850)
        for bad in ["打车一百五元","宠物四十五元半","明天早餐30元","不要记45元","给猫洗澡2次","拿铁1,200元"] {
            precondition((try? SpokenLedger.parse(bad)) == nil)
        }
        let meal = try SpokenLedger.parse("今天中午和老婆吃火锅花了168", now: now)
        precondition(meal.0 == 16800 && meal.1 == "火锅" && !meal.3)
        precondition(SpokenLedger.category(meal.1) == "dining")
        let travel = try SpokenLedger.parse("昨天打车花了23.65", now: now)
        precondition(travel.0 == 2365 && travel.2 == Calendar.current.date(byAdding: .day, value: -1, to: now))
        precondition(SpokenLedger.category(travel.1) == "transport")
        let salary = try SpokenLedger.parse("工资到账7500元", now: now)
        precondition(salary.0 == 750000 && salary.3)
        for bad in ["今天午餐","转账50","退款20","0元","-10元","咖啡19.999","打车28晚餐59","1万元","3毛"] {
            precondition((try? SpokenLedger.parse(bad)) == nil)
        }
        precondition(MoneyFormat.expressionCents("28.5+12-5") == 3550)
        precondition(MoneyFormat.expressionCents("1+") == nil)
        precondition(MoneyFormat.display(1000, hidden: true) == "¥****")
        let c = Calendar(identifier: .gregorian)
        let feb = c.date(from: DateComponents(year: 2024, month: 2, day: 1))!
        precondition(ScheduleMath.next(from: feb, day: 31, annualMonth: nil, calendar: c) == 28)
        precondition(ScheduleMath.next(from: feb, day: 1, annualMonth: 3, calendar: c) == 29)
        precondition(ScheduleMath.next(from: feb, day: 1, annualMonth: 1, calendar: c) == 335)
        precondition(ScheduleMath.due(in: feb, day: 5, annualMonth: 4, calendar: c) == nil)
        precondition(ScheduleMath.budget([10100,10200,10300]) == 11000)
        precondition(ScheduleMath.budget([0,1200,2200]) == nil)
        precondition(ScheduleMath.unusual(20000, comparedTo: [10000,9000,11000]))
        precondition(!ScheduleMath.unusual(10000, comparedTo: [0,0,100]))
        precondition(ReceiptTotals.total(["合计 100", "优惠合计 25", "实付 ¥75.00"]) == "75.00")
        precondition(ReceiptTotals.total(["合计", "¥1,299.80"]) == "1299.80")
        precondition(ReceiptTotals.price("订单号 803413472846") == nil)
        let multi = try SpokenLedger.batch("早餐15，午饭35，下午咖啡18",now:now)
        precondition(multi.count == 3 && multi.reduce(0) { $0 + $1.0 } == 6800)
        precondition((try? SpokenLedger.batch("早餐15，午饭",now:now)) == nil)
        precondition((try? SpokenLedger.batch("早餐15，退款20",now:now)) == nil)
        precondition(MoneyFormat.expressionCents("10.05+9.95-2.01") == 1799)
        print("Entry, category, amount and privacy checks passed")
    }
}
