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
        guard !text.contains("转账"), !text.contains("退款"), !text.contains("分之"),
              text.range(of: #"[0-9][,，][0-9]|[0-9][百千万]|[0-9]毛|[0-9]角"#, options: .regularExpression) == nil else {
            throw LedgerError("请用一个数字表示元和小数，退款和转账请手动选择类型。")
        }
        let pattern = try NSRegularExpression(pattern: #"[0-9]+(?:[.][0-9]+)?"#)
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let range = Range(matches[0].range, in: text),
              let cents = MoneyFormat.parse(String(text[range])), cents > 0,
              !text.contains("-") else {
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

}

extension SpokenLedger {
    static func batch(_ input: String, now: Date = Date()) throws -> [(Int,String,Date,Bool)] {
        let parts = input.components(separatedBy: CharacterSet(charactersIn:"，,；;、。\n"))
            .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (2...20).contains(parts.count) else { throw LedgerError("请用逗号或分号分隔 2 至 20 笔收支") }
        return try parts.map {
            let row = try parse($0,now:now)
            guard !row.1.isEmpty else { throw LedgerError("每笔都要有名称和金额，请核对分隔符") }
            return row
        }
    }
}\n