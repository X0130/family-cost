import Foundation

@main
struct EntrySelfVerify {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1800000000)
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
        print("Entry, category, amount and privacy checks passed")
    }
}
