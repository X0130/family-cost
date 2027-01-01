import Foundation
import CryptoKit

// Only these fields survive the on-device filter. No source file, card number,
// original order number or unrelated payment is passed to the ledger.
struct PocketLine {
    var merchant: String
    var cents: Int
    var type: TransactionType
    var date: Date
    var incoming = false
    var member = ""
    var method = ""
    var order = ""
    var priorTransfer = ""
    var inferredDay = false
    var missingClock = false
    var uncertain = false
}

struct PocketStatement {
    var rows = [PocketLine]()
    var ignored = 0
    var failed = 0
    static var calendar: Calendar {
        var c = Calendar(identifier:.gregorian)
        c.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        return c
    }

    static func orderKey(_ number:String, type:TransactionType) -> String {
        PaymentOrder.key(number,type:type)
    }

    static func digest(_ s:String) -> String {
        SHA256.hash(data:Data(s.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    private static func clean(_ value:String) -> String {
        value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func isPocket(_ text:String) -> Bool {
        let value = clean(text).replacingOccurrences(of:" ",with:"")
        return value.hasPrefix("支付宝小荷包") || value.hasPrefix("小荷包") ||
            value.hasPrefix("支付宝-小荷包") || value.hasPrefix("支付宝·小荷包")
    }
    private static func amount(_ value:String) -> Int? {
        let raw = clean(value).trimmingCharacters(in:CharacterSet(charactersIn:"¥￥元 +−-"))
        guard raw.range(of:#"^(?:\d{1,10}|\d{1,3}(?:,\d{3})+)(?:\.\d{1,2})?$"#,options:.regularExpression) != nil else { return nil }
        let parts = raw.replacingOccurrences(of:",",with:"").components(separatedBy:".")
        guard let whole = Int(parts[0]), whole < 10_000_000_000 else { return nil }
        let cents = whole * 100 + (parts.count == 2 ? Int((parts[1]+"0").prefix(2)) ?? 0 : 0)
        return cents > 0 ? cents : nil
    }

    // Read by column name only. A shifted/malformed row must not inherit a payment method.
    private static func cells(_ line:String) -> [String] {
        var cells = [String](), field = ""
        var quoted = false
        var i = line.startIndex
        while i < line.endIndex {
            let char = line[i]
            i = line.index(after:i)
            if char == "\"" {
                if quoted, i < line.endIndex, line[i] == "\"" {
                    field.append("\"")
                    i = line.index(after:i)
                } else { quoted.toggle() }
            } else if char == "," && !quoted {
                cells.append(clean(field))
                field = ""
            } else { field.append(char) }
        }
        if quoted { return [] }
        cells.append(clean(field))
        return cells
    }

    static func csv(_ text:String) -> PocketStatement? {
        let lines = text.replacingOccurrences(of:"\u{FEFF}",with:"").components(separatedBy:.newlines)
        guard let start = lines.firstIndex(where:{ $0.contains("交易时间") && $0.contains("金额") && $0.contains("交易对方") }) else { return nil }
        let header = cells(lines[start])
        func index(_ keys:String...) -> Int? { header.firstIndex { keys.contains($0) } }
        guard let when = index("交易时间"), let who = index("交易对方"),
              let direction = index("收/支","收支","收/支类型"), let money = index("金额(元)","金额"),
              let method = index("收/付款方式","付款方式","支付方式","收付款方式"),
              let state = index("交易状态","当前状态"),
              header.contains("商品说明") || header.contains("收/付款方式") else { return nil }
        let order = index("交易订单号","交易号","交易单号","交易流水号","订单号")
        let category = index("交易分类","交易类型"), goods = index("商品说明"), member = index("付款成员","成员","付款人")
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        fmt.isLenient = false
        var result = PocketStatement()
        for raw in lines.dropFirst(start+1) {
            if raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || raw.hasPrefix("---") { continue }
            let c = cells(raw)
            func field(_ i:Int?) -> String { if let i, c.indices.contains(i) { return c[i] }; return "" }
            let party = field(who), pay = field(method)
            let explicitPocket = isPocket(pay)
            let walletMovement = party.hasPrefix("支付宝小荷包") || party.hasPrefix("小荷包(") || party == "小荷包"
            guard explicitPocket || walletMovement else { result.ignored += 1; continue }
            guard c.count == header.count || (c.count == header.count+1 && c.last == "") ||
                (c.count == header.count-1 && header.last == "") else { result.failed += 1; continue }
            let status = field(state), label = field(category), note = field(goods), sign = field(direction)
            let stamp = field(when).replacingOccurrences(of:"/",with:"-")
            let normalize = stamp.filter { $0 == ":" }.count == 1 ? stamp+":00" : stamp
            guard c.count >= max(when,who,direction,money,method,state)+1,
                  let date = fmt.date(from:normalize), let cents = amount(field(money)),
                  !party.isEmpty, party != "/" else { result.failed += 1; continue }
            let originalDebit = explicitPocket && sign == "支出" && !label.hasPrefix("退款") &&
                (status.contains("部分退款") || status == "已退款" || status == "退款成功") &&
                !BankTextParser.refundPendingOrFailed(status)
            guard originalDebit || ["交易成功","支付成功","付款成功","转账成功","转入成功","转出成功","收款成功","已完成","已支付","退款成功","退款已入账","退款已到账","已退款","已收款"].contains(status) else {
                result.ignored += 1
                continue
            }
            let type: TransactionType
            var incoming = false, uncertain = false
            let hints = label + "|" + note + "|" + status
            if originalDebit {
                type = .expense
            } else if status.contains("退款") || label.contains("退款") || sign.contains("退款") || note.hasPrefix("退款") {
                // An original expense marked refunded is not a second incoming payment.
                guard explicitPocket, sign != "支出", !BankTextParser.refundPendingOrFailed(hints) else { result.failed += 1; continue }
                type = .refund
            } else if walletMovement && (label.contains("收益") || note.hasPrefix("收益")) {
                type = .income
                uncertain = true
            } else if walletMovement || label.contains("转账") || label.contains("转入") || label.contains("转出") || sign.contains("不计收支") || label.contains("还款") {
                type = .transfer
                incoming = hints.contains("转入") || (!hints.contains("转出") && (walletMovement ? sign == "支出" : sign == "收入"))
                uncertain = true
            } else if explicitPocket && sign == "支出" {
                type = .expense
            } else if explicitPocket && sign == "收入" {
                type = .income
                uncertain = true
            } else { result.failed += 1; continue }
            result.rows.append(PocketLine(merchant:party,cents:cents,type:type,date:date,incoming:incoming,
                member:field(member),method:explicitPocket ? pay : party,order:orderKey(field(order),type:type),
                priorTransfer:(type == .transfer || type == .expense) ? PaymentOrder.priorTransferKey(field(order)) : "",uncertain:uncertain || pay.contains("+") || pay.contains("组合")))
        }
        return result
    }

    private static let clockPattern = #"(?<![0-9])(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?"#
    private static let dayPattern = #"今天|昨天|前天|(?<!\d)(?:20\d{2}[-./年])?(?:0?[1-9]|1[012])[-./月](?:0?[1-9]|[12]\d|3[01])(?!\d)日?"#
    private static let moneyPattern = #"(?:[+−-][¥￥]?|[¥￥][+−-]?)(?:\d{1,3}(?:,\d{3})+|\d{1,10})\.\d{2}(?!\d)元?$"#
    private static func dateFor(_ day:String?,_ time:String?,now:Date) -> Date? {
        let c = calendar
        var start = c.startOfDay(for:now)
        if let day {
            if day == "昨天" || day == "前天" {
                start = c.date(byAdding:.day,value:day == "昨天" ? -1 : -2,to:start) ?? start
            } else if day != "今天" {
                let parts = day.split { !$0.isNumber }.compactMap { Int($0) }
                guard parts.count >= 2 else { return nil }
                let month = parts[parts.count-2], d = parts[parts.count-1]
                let year = parts.count == 3 ? parts[0] : c.component(.year,from:start)
                guard var exact = c.date(from:DateComponents(year:year,month:month,day:d)),
                      c.component(.month,from:exact) == month, c.component(.day,from:exact) == d else { return nil }
                if parts.count == 2 && exact > start { exact = c.date(byAdding:.year,value:-1,to:exact) ?? exact }
                start = exact
            }
        }
        let t = (time ?? "").split(separator:":").compactMap { Int($0) }
        if t.count < 2 { return day == nil || c.isDate(start,inSameDayAs:now) ? now : start }
        return c.date(bySettingHour:t[0],minute:t[1],second:t.count > 2 ? t[2] : 0,of:start)
    }

    // A merchant called “支付宝小荷包” in the first few transactions is not a page title.
    // Only the first navigation heading (after an optional status bar) can scope a whole page.
    private static func dedicatedPage(_ tokens:[String]) -> Bool {
        let status = #"^(?:[01]?\d|2[0-3]):[0-5]\d(?:[45]G|WiFi|LTE)?(?:\d{1,3}%?)?$"#
        let top = tokens.drop(while:{ CaptureParser.find(status,in:$0) != nil })
        let trim = CharacterSet(charactersIn:"<>‹›〈〉…·.←返回")
        guard let first = top.first?.trimmingCharacters(in:trim) else { return false }
        let sections = ["明细","账单","收支明细","账单明细","收支记录","支出明细","支出"]
        for prefix in ["支付宝小荷包","小荷包"] {
            if sections.contains(where:{ first == prefix + $0 }) { return true }
            if first == prefix, let second = top.dropFirst().first, sections.contains(second) { return true }
        }
        return false
    }

    static func screenshot(_ lines:[OCRLine], now:Date = Date()) -> PocketStatement {
        let tokens = CaptureParser.rows(lines)
        var result = PocketStatement()
        if PaymentOrder.isMemberDetail(tokens) {
            guard let b = PaymentOrder.memberExpense(tokens,now:now), let created = b.created else {
                result.failed = 1
                return result
            }
            result.rows = [PocketLine(merchant:b.merchant,cents:b.amountCents,type:.expense,date:created,
                member:b.payerLabel,method:"小荷包",order:b.orderKey,priorTransfer:b.priorTransfer,uncertain:b.orderKey.isEmpty)]
            return result
        }
        let messages = tokens.contains { $0.contains("支付消息") || $0.contains("付款成功") || $0.contains("支付成功") || $0.contains("转入成功") || $0.contains("转出成功") }
        if messages || !dedicatedPage(tokens) || tokens.contains(where:{ $0.contains("付款方式") || $0.contains("支付方式") || $0.contains("扣款方式") }) {
            if case let .payments(items,skipped) = CaptureParser.parse(lines) {
                result.failed = skipped
                for entry in items {
                    let b = entry.bill
                    guard !b.ambiguousRefundAmount else { result.failed += 1; continue }
                    let method = isPocket(b.paymentMethod) && tokens.indices.contains { i in
                        let token = tokens[i]
                        guard let label = ["付款方式","支付方式","扣款方式"].first(where:{ token.contains($0) }) else { return false }
                        let value = (token.components(separatedBy:label).last ?? "").trimmingCharacters(in:CharacterSet(charactersIn:":："))
                        return isPocket(value.isEmpty && i+1 < tokens.count ? tokens[i+1] : value)
                    }
                    let move = b.type == .transfer && isPocket(b.merchant)
                    guard method || move else { result.ignored += 1; continue }
                    let day = items.count == 1 ? tokens.filter { !$0.contains("¥") && CaptureParser.find(moneyPattern,in:$0) == nil && ($0.contains("年") || $0.contains("月") || $0.contains("天") || $0.contains("-") || $0.contains("/")) }.compactMap { CaptureParser.find(dayPattern,in:$0) }.first : nil
                    let clock = entry.clock ?? (items.count == 1 ? tokens.dropFirst().compactMap { CaptureParser.find(clockPattern,in:$0) }.first : nil)
                    guard let date = b.created ?? dateFor(day,clock,now:now) else { result.failed += 1; continue }
                    result.rows.append(PocketLine(merchant:b.merchant,cents:b.amountCents,type:b.type,date:date,
                        incoming:b.suggestedNote.contains("转入"),method:method ? b.paymentMethod : b.merchant,order:b.orderKey,priorTransfer:b.priorTransfer,
                        inferredDay:b.created == nil && day == nil,missingClock:b.created == nil && clock == nil,
                        uncertain:b.ambiguousPaymentTime || (b.created == nil && clock == nil) || b.type == .transfer || b.paymentMethod.contains("+") || b.paymentMethod.contains("组合")))
                }
            }
            return result
        }
        let anchors = tokens.indices.filter { CaptureParser.find(moneyPattern,in:tokens[$0]) != nil }
        var day:String?
        for (n,i) in anchors.enumerated() {
            let raw = tokens[i]
            guard let value = CaptureParser.find(moneyPattern,in:raw), let cents = amount(value) else { continue }
            let next = n+1 < anchors.count ? anchors[n+1] : tokens.count
            let lower = n == 0 ? 0 : anchors[n-1]+1
            let before = tokens[lower..<i]
            let suffix = tokens[(i+1)..<min(i+4,next)]
            var name = String(raw.dropLast(value.count))
            if name.isEmpty, let previous = before.last, CaptureParser.find(clockPattern,in:previous) == nil { name = previous }
            let banned = ["累计","合计","总计","余额","可用","本月支出","本月收入","本月消费","支出合计","收入合计","明细","已关闭","已取消","失败","待支付","待付款","处理中","退款中","总资产","预算"]
            guard !name.isEmpty, name.count <= 80, !banned.contains(where:{ name.contains($0) }),
                  !["支出","收入","消费","今日","昨天","本月"].contains(name) else { continue }
            let detail = suffix.first(where:{ CaptureParser.find(clockPattern,in:$0) != nil }) ?? ""
            guard !["失败","已取消","已关闭","待支付","待付款","处理中","退款中"].contains(where:{ detail.contains($0) }) else { result.ignored += 1; continue }
            if let heading = before.compactMap({ CaptureParser.find(dayPattern,in:$0) }).last { day = heading }
            if let stamp = CaptureParser.find(dayPattern,in:name+"|"+detail) { day = stamp }
            let time = CaptureParser.find(clockPattern,in:raw+"|"+detail)
            guard let date = dateFor(day,time,now:now) else { result.failed += 1; continue }
            let sign = value.contains("+")
            let heading = name+"|"+detail
            let transfer = ["转入","转出","转账","存入","取出","充值","提现","还款"].contains(where:{heading.contains($0)})
            let kind:TransactionType = transfer ? .transfer : heading.contains("退款") ? .refund : sign ? .income : .expense
            if kind == .refund && (!sign || BankTextParser.refundPendingOrFailed(heading + suffix.joined())) {
                result.ignored += 1
                continue
            }
            var member = ""
            if let s = CaptureParser.find(#"(?:付款人|成员|支付人)[:：]?[\p{L}·]{1,15}"#,in:heading) {
                member = String(s.dropFirst(s.hasPrefix("成员") ? 2 : 3)).trimmingCharacters(in:CharacterSet(charactersIn:":："))
            }
            name = name.replacingOccurrences(of:clockPattern,with:"",options:.regularExpression)
                .replacingOccurrences(of:dayPattern,with:"",options:.regularExpression)
            guard !name.isEmpty else { result.failed += 1; continue }
            result.rows.append(PocketLine(merchant:name,cents:cents,type:kind,date:date,
                incoming:heading.contains("转入") || heading.contains("存入") || sign,member:member,method:"小荷包",
                inferredDay:day == nil,missingClock:time == nil,
                uncertain:time == nil || transfer || kind == .income || (!sign && !value.contains("-") && !value.contains("−"))))
        }
        return result
    }
}

// Match across devices and members. Two different official order numbers are
// stronger evidence than equal timestamps, amounts or descriptions.
struct PocketKey {
    let id:String
    let order:String
    let cents:Int
    let type:TransactionType
    let date:Date
    let merchant:String
    let pocket:Bool
    var scheduled = false
    var missingTime = false
    var priorTransfer = ""

    var bucket:String { "\(type.rawValue)|\(cents)" }
    var normalized:String { merchant.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isNumber || $0.isLetter } }
}

struct PocketMatch:Equatable {
    var exact = false
    var existingID: String?
    var possible:Set<String> = []
    var clear:Bool { !exact && possible.isEmpty }

    func retainedChoice(_ choice:Bool?,previous:PocketMatch) -> Bool? {
        if choice == false { return false }
        if exact || (!clear && self != previous) { return nil }
        return choice
    }
}

struct PocketIndex {
    private var orders: [String:PocketKey] = [:]
    private var amounts: [String:[PocketKey]] = [:]

    mutating func add(_ line:PocketKey) {
        if !line.order.isEmpty { orders[line.order] = line }
        amounts[line.bucket,default:[]].append(line)
    }

    func match(_ row:PocketKey) -> PocketMatch {
        if !row.order.isEmpty, let old = orders[row.order] ?? orders[row.priorTransfer] {
            // Distinct partial refunds may share a parent order number.
            if old.cents != row.cents || (row.type == .refund && abs(old.date.timeIntervalSince(row.date)) > 90) {
                return PocketMatch(possible:[old.id])
            }
            return PocketMatch(exact:true,existingID:old.id)
        }
        var result = PocketMatch()
        for old in amounts[row.bucket] ?? [] {
            if !old.order.isEmpty && !row.order.isEmpty && old.order != row.order { continue }
            let delta = abs(old.date.timeIntervalSince(row.date))
            if delta <= 90 || (old.scheduled && delta <= 4*86400) ||
               ((old.missingTime || row.missingTime) && PocketStatement.calendar.isDate(old.date,inSameDayAs:row.date)) {
                if old.pocket || old.scheduled || old.normalized == row.normalized {
                    result.possible.insert(old.id)
                }
            }
        }
        return result
    }
}
