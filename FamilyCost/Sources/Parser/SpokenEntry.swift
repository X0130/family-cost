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

    struct Instruction {
        var text: String
        var family: Bool?
        var account: String?
        var correction: (Int,Int)?
    }

    static func instruction(_ raw:String) throws -> Instruction {
        var result = Instruction(text:try normalized(raw))
        if ["改成","改为","修改","更正","刚才那笔","上一笔","删除","撤销"].contains(where:result.text.contains) {
            let regex = try NSRegularExpression(pattern:#"^(?:请|帮我)?(?:把)?(?:刚才那笔|刚刚那笔|上一笔|上笔)([0-9]+(?:\.[0-9]{1,2})?)(?:元|块)?[,，]?(?:改成|改为)([0-9]+(?:\.[0-9]{1,2})?)(?:元|块)?[。！.]?$"#)
            let s = result.text
            guard let m = regex.firstMatch(in:s,range:NSRange(s.startIndex...,in:s)),
                  let a = Range(m.range(at:1),in:s),let b = Range(m.range(at:2),in:s),
                  let from = MoneyFormat.parse(String(s[a])),let to = MoneyFormat.parse(String(s[b])),
                  min(from,to) > 0, from != to else { throw LedgerError("请说「刚才那笔45元改成54元」。删除请在详情中操作。") }
            result.correction = (from,to)
            return result
        }
        for word in ["家庭账本","个人账本","我的账本","家庭帐本","个人帐本","我的帐本"] where result.text.contains(word) {
            guard result.family == nil else { throw LedgerError("不同账本请分开记") }
            result.family = word.hasPrefix("家庭")
            for prefix in ["记到","记在","计入","记入","算到","存到",""] {
                result.text = result.text.replacingOccurrences(of:prefix+word,with:"")
            }
        }
        for word in ["支付宝小荷包","小荷包","支付宝","微信支付","微信","银行卡","信用卡","现金","招商银行"] where result.text.contains(word) {
            guard result.account == nil else { throw LedgerError("涉及多个账户，请分开记账") }
            switch word {
            case "支付宝小荷包": result.account = "小荷包"
            case "微信支付": result.account = "微信"
            default: result.account = word
            }
            for prefix in ["使用","通过","用","从",""] {
                result.text = result.text.replacingOccurrences(of:prefix+word,with:"")
            }
        }
        result.text = result.text.trimmingCharacters(in:CharacterSet(charactersIn:"，,。；;"))
        return result
    }

    static func suggestedCategory(_ name:String) -> String? {
        if name.contains("早餐") || name.contains("早饭") { return "dining.breakfast" }
        if name.contains("午餐") || name.contains("午饭") { return "dining.lunch" }
        if name.contains("晚餐") || name.contains("晚饭") { return "dining.dinner" }
        if name.contains("打车") || name.contains("滴滴") { return "transport.taxi" }
        return category(name)
    }

    static func category(_ text: String) -> String? {
        if ["猫洗","狗洗","宠物","猫咪","狗狗","小狗","小猫","给猫","给狗","猫粮","狗粮","猫砂","宠物店"].contains(where:text.contains) {
            if ["洗澡","洗护","洗了澡","洗个澡","美容","剪毛","修毛","洗个热水澡"].contains(where:text.contains) { return "pets.groom" }
            if ["看病","疫苗","绝育","驱虫","医院","看医生"].contains(where:text.contains) { return "pets.clinic" }
            if ["粮","罐头","零食"].contains(where:text.contains) { return "pets.food" }
            return "pets"
        }
        return keywords.first { pair in pair.1.contains { text.contains($0) } }?.0
    }

    // Convert currency phrases only. Don't turn a name like "一点点" into a price.
    private static func chineseInteger(_ word: String) -> Int? {
        let digits: [Character:Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        let weights: [Character:Int] = ["十":10,"百":100,"千":1000]
        var result = 0, last = 10000
        var pending: Int?
        var zero = false
        for c in word {
            if let digit = digits[c] {
                guard pending == nil else { return nil }
                if digit == 0 && word.count > 1 { zero = true; continue }
                pending = digit
            } else if let unit = weights[c] {
                guard unit < last, pending != nil || (result == 0 && unit == 10) else { return nil }
                result += (pending ?? 1) * unit
                last = unit
                pending = nil
                zero = false
            } else { return nil }
        }
        if pending != nil && last >= 100 && last < 10000 && !zero { return nil }
        return result + (pending ?? 0)
    }

    static func normalized(_ raw: String) throws -> String {
        guard raw.count <= 1500 else { throw LedgerError("这句话太长，请分开记账") }
        var text = raw.precomposedStringWithCompatibilityMapping
        text = text.replacingOccurrences(of:" ",with:"")
            .replacingOccurrences(of:#"话费了(?=[0-9零〇一二两三四五六七八九十百千￥¥])"#,with:"花费了",options:.regularExpression)
        text = text.replacingOccurrences(of:#"([0-9零〇一二两三四五六七八九十百千])(?:块|元)([零〇一二两三四五六七八九0-9])(?:毛|角)?(?=$|[。！,，；;])"#,with:"$1点$2元",options:.regularExpression)
        text = text.replacingOccurrences(of:#"([0-9])点([0-9]{1,2})元"#,with:"$1.$2元",options:.regularExpression)
        let re = try NSRegularExpression(pattern:#"([零〇一二两三四五六七八九十百千]+)(?:点([零〇一二两三四五六七八九]+))?(?=元|块)"#)
        for m in re.matches(in:text,range:NSRange(text.startIndex...,in:text)).reversed() {
            guard let all = Range(m.range,in:text), let integer = Range(m.range(at:1),in:text),
                  let n = chineseInteger(String(text[integer])) else { throw LedgerError("请把金额改成数字后再识别") }
            var amount = String(n)
            if let r = Range(m.range(at:2),in:text) {
                guard text[r].count <= 2 else { throw LedgerError("金额最多保留两位小数") }
                amount += "." + text[r].compactMap { chineseInteger(String($0)).map { String($0) } }.joined()
            }
            text.replaceSubrange(all,with:amount)
        }
        guard text.range(of:#"[0-9]点[零〇一二两三四五六七八九]|[零〇一二两三四五六七八九十百千]点[0-9]|[0-9](?:元|块)[零〇一二两三四五六七八九半]|[0-9]万|[零〇一二两三四五六七八九十百千万][毛角万]|[0-9][,，][0-9]"#,options:.regularExpression) == nil else {
            throw LedgerError("金额有歧义，请用数字和小数点填写，如 45.50 元")
        }
        return text
    }

    // The timer is only available for a single, affirmative utterance with an
    // explicit currency unit. Other phrases can still be reviewed by hand.
    static func handsFreeCandidate(_ input:String,confidence:Float) -> Bool {
        guard confidence >= 0.75, let text = try? normalized(input),
              text.range(of:#"^[^0-9,，、。!！？?;；\n]{1,28}[0-9]{1,10}(?:\.[0-9]{1,2})?(?:元|块)钱?[。.!！]?$"#,options:.regularExpression) != nil,
              !["没","不","别","退","转账","取消","大概","可能","如果","预算","预计","打算","准备","计划","要花","还没","大约","应该","差不多","明天","下次","借","欠","上次","减去","共计","总共","合计","负","一共","还有","或者","刚才说错","更正","每月","每周","每年","去年","上周","个月","星期","上个","点钟","明年","多花","上月","上年","上旬","上季度","每次","每个月","负数","前几天","前日","之后","怎么","还要","想买","打算","能否","以为","不要","省下","少了","抵扣","优惠","满减","想花","试一试","测试"].contains(where:text.contains),
              let row = try? parse(text), !row.1.isEmpty else { return false }
        return row.3 ? row.1.contains("工资") || row.1.contains("奖金") : category(row.1) != nil
    }

    static func parse(_ input: String, now: Date = Date()) throws -> (Int, String, Date, Bool) {
        let text = try normalized(input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("转账"), !text.contains("退款"), !text.contains("分之"),
              !["明天","后天","上周","上个月","上月","上星期","不要记","不记账","没花","取消","还款","借款"].contains(where:text.contains),
              text.range(of:#"[0-9](?:月|日|号|点|时|分|年|折|个|斤|公斤|%|岁|次|只|公里|杯|份)"#,options:.regularExpression) == nil,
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
        for word in ["花费了","消费了","支出了","支付了","付了","给我记一笔","帮我记一笔","帮我记","前天","昨天","今天","上午","下午","晚上","中午","我和老婆","和老婆","和老公","我们","花了","花费","支付","用了","收入","收到","支出","块钱","元钱"] {
            label = label.replacingOccurrences(of: word, with: "")
        }
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: " 元块￥¥，。了吃在,.!?！？、｡"))
        for prefix in ["我给","我在","我","给"] where label.hasPrefix(prefix) && label.count > prefix.count {
            label.removeFirst(prefix.count)
            break
        }
        return (cents, String(label.prefix(50)), when, income)
    }

}

extension SpokenLedger {
    static func batch(_ input: String, now: Date = Date()) throws -> [(Int,String,Date,Bool)] {
        let parts = try normalized(input).components(separatedBy: CharacterSet(charactersIn:"，,；;、。\n"))
            .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (2...20).contains(parts.count) else { throw LedgerError("请用逗号或分号分隔 2 至 20 笔收支") }
        return try parts.map {
            let row = try parse($0,now:now)
            guard !row.1.isEmpty else { throw LedgerError("每笔都要有名称和金额，请核对分隔符") }
            return row
        }
    }
}
