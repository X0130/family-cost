import Foundation

struct SpokenLedger {
    static let keywords: [(String, [String])] = [
        ("dining", ["餐饮","火锅","中午吃","吃饭","咖啡","奶茶","早餐","午餐","晚餐","午饭","晚饭","饭店","烧烤","美食","面馆","外卖"]),
        ("groceries", ["买菜","日用","超市","水果","生鲜","菜场","便利店"]),
        ("transport", ["打车","地铁","公交","油费","加油","停车","交通","高铁","滴滴","充电桩"]),
        ("utilities", ["水费","电费","物业","燃气"]), ("shopping", ["购物","淘宝","衣服","京东","拼多多"]),
        ("housing", ["房贷","房租"]), ("medical", ["看病","药房","医院","买药"]),
        ("entertainment", ["电影","旅游","娱乐","健身"]), ("telecom", ["会员","话费","流量","订阅","宽带"])
    ]

    static func category(_ text: String) -> String? {
        keywords.first { pair in pair.1.contains { text.contains($0) } }?.0
    }

    static func parse(_ input: String, now: Date = Date()) throws -> (Int, String, Date, Bool) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = try NSRegularExpression(pattern: #"[0-9]+(?:[.][0-9]+)?"#)
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let range = Range(matches[0].range, in: text),
              let cents = MoneyFormat.parse(String(text[range])), cents > 0,
              !text.contains("-"), !text.contains("万"), !text.contains("千元"),
              !text.contains("退款"), !text.contains("转账") else {
            throw LedgerError("请口述一笔收支，金额用一个数字表示。退款和转账请手动选择类型。")
        }
        let income = ["工资","收入","收到","到账","奖金","入账"].contains { text.contains($0) }
        let offset = text.contains("前天") ? -2 : text.contains("昨天") ? -1 : 0
        let when = Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now
        var label = text.replacingCharacters(in: range, with: "")
        for word in ["前天","昨天","今天","上午","下午","晚上","中午","我和老婆","和老婆","和老公","我们","花了","花费","支付了","支付","用了","收入","收到","支出","块钱","元钱"] {
            label = label.replacingOccurrences(of: word, with: "")
        }
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: " 元块￥¥，。了吃在"))
        return (cents, String(label.prefix(50)), when, income)
    }

    struct Answer {
        let title: String
        let cents: Int
        let rows: [TransactionRecord]
    }

    static func query(_ input: String, scope: ViewScope, now: Date = Date()) throws -> Answer {
        let cal = Calendar.current
        var q = input.replacingOccurrences(of: " ", with: "")
        let period: Calendar.Component = q.contains("年") ? .year : q.contains("周") || q.contains("星期") ? .weekOfYear :
            q.contains("今天") || q.contains("昨天") ? .day : .month
        let previous = ["上月","上个月","昨天","上周","上星期","去年"].contains { q.contains($0) }
        let anchor = cal.date(byAdding: period, value: previous ? -1 : 0, to: now) ?? now
        guard let range = cal.dateInterval(of: period, for: anchor) else { throw LedgerError("无法确定时间") }
        let income = q.contains("收入") || q.contains("赚")
        let words = ["上个月","这个月","本月","上月","今天","昨天","本周","这周","上周","上星期","这星期","今年","去年","本年",
                     "一共","总共","花费","花了","多少","多少钱","花","钱","支出","消费","收入","赚了","了","我","查一下","查查","的","在","？","?"]
        for word in words { q = q.replacingOccurrences(of: word, with: "") }
        let exact = BillCategory.all.first { $0.name == q }?.id ?? ["餐饮":"dining","交通":"transport","购物":"shopping","医疗":"medical","娱乐":"entertainment"][q]
        let rows = try DatabaseManager.shared.fetchTransactions(scope: scope, interval: range).filter { tx in
            guard (income ? tx.type == .income : tx.netCost != 0) else { return false }
            if q.isEmpty { return true }
            if let exact { return tx.costCategory == exact }
            return [tx.merchant,tx.note,tx.eventTag,tx.paidByName,tx.paymentLabel,BillCategory.find(tx.costCategory).name]
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
        let total = rows.reduce(0) { $0 + (income ? $1.amountCents : $1.netCost) }
        let dates = range.start.formatted(date: .numeric, time: .omitted) + " – " + range.end.addingTimeInterval(-1).formatted(date: .numeric, time: .omitted)
        return Answer(title: "\(dates) · \(q)\(income ? "收入" : "净支出")", cents: total, rows: rows)
    }
}
