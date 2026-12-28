import Foundation

extension SpokenLedger {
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
        if q.contains("谁") || q.contains("对比") || q.contains("比较") {
            for word in ["花得更多","花的更多","花了更多","花得多","花的多","谁花得多","我和老婆","我和老公","我和家人","我俩","两人","家人","谁","更多","比较","对比","上花","上面"] {
                q = q.replacingOccurrences(of:word,with:"")
            }
        }
        let words = ["上个月","这个月","本月","上月","今天","昨天","本周","这周","上周","上星期","这星期","今年","去年","本年",
                     "一共","总共","花费","花了","多少","多少钱","花","钱","支出","消费","收入","赚了","了","我","查一下","查查","的","在","？","?"]
        for word in words { q = q.replacingOccurrences(of: word, with: "") }
        let exact = BillCategory.all.first { $0.name == q }?.id ?? ["餐饮":"dining","交通":"transport","购物":"shopping","医疗":"medical","娱乐":"entertainment"][q]
        let rows = try DatabaseManager.shared.fetchTransactions(scope: scope, interval: range).filter { tx in
            guard (income ? tx.type == .income : tx.netCost != 0) else { return false }
            if q.isEmpty { return true }
            if let exact, tx.costCategory == exact || BillCategory.find(tx.costCategory).groupID == exact { return true }
            if q == "外卖" && (tx.merchant.contains("饿了么") || tx.note.contains("外卖")) { return true }
            return [tx.merchant,tx.note,tx.eventTag,tx.paidByName,tx.paymentLabel,BillCategory.find(tx.costCategory).name]
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
        let total = rows.reduce(0) { $0 + (income ? $1.amountCents : $1.netCost) }
        let dates = range.start.formatted(date: .numeric, time: .omitted) + " – " + range.end.addingTimeInterval(-1).formatted(date: .numeric, time: .omitted)
        return Answer(title: "\(dates) · \(q)\(income ? "收入" : "净支出")", cents: total, rows: rows)
    }
}
