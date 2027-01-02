import CryptoKit
import CoreGraphics
import Foundation

struct OCRLine {
    let text: String
    let box: CGRect // Vision normalized coordinates (origin at bottom-left, 0...1)
}

enum PaymentChannel: String {
    case wechatPay = "微信支付"
    case alipay = "支付宝"
    case bankBill = "银行动账"
    case applePay = "Apple Pay"
    case takeawayOrder = "外卖/电商订单"
    case paperReceipt = "纸质小票"
    case unknown = "其他"
}

struct ParsedBill {
    let channel: PaymentChannel
    let type: TransactionType
    var amountCents: Int
    let merchant: String
    let paymentMethod: String
    var suggestedNote: String = ""
    var externalEventId: String? = nil
    let confidence: Double
    var orderKey = ""
    var priorTransfer = ""
    var payerLabel = ""
    var created: Date?
    var ambiguousPaymentTime = false
    var ambiguousRefundAmount = false
}

// Only the digest is stored in a transaction. A shared order must have the same
// identity on two offline devices, irrespective of who captured it or when.
enum PaymentOrder {
    static func key(_ number:String,type:TransactionType,channel:PaymentChannel = .alipay) -> String {
        // The bank export may call a member withdrawal a transfer. It is the
        // same Alipay order, but refunds and receipts retain their own identity.
        let kind:TransactionType = channel == .alipay && type == .transfer ? .expense : type
        return typedKey(number,type:kind,channel:channel)
    }

    static func priorTransferKey(_ number:String) -> String {
        typedKey(number,type:.transfer,channel:.alipay)
    }

    private static func typedKey(_ number:String,type:TransactionType,channel:PaymentChannel) -> String {
        let order = number.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (8...100).contains(order.count), order.range(of:#"^[a-zA-Z0-9_-]+$"#,options:.regularExpression) != nil else { return "" }
        let data = Data((channel.rawValue + "|" + order + "|" + type.rawValue).utf8)
        return "order:" + SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }

    static func sharedID(_ key:String) -> String? {
        guard key.hasPrefix("order:"), key.count == 70 else { return nil }
        // Keep compatibility with records made by the Pocket importer.
        return "pocket_" + String(key.dropFirst(6).prefix(32))
    }

    static let unknownPayer = "待选成员"

    static func aliases(_ raw:String) -> Set<String> {
        guard raw != unknownPayer else { return [] }
        let name = raw.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of:"·",with:".")
        let parts = name.split(whereSeparator:{ $0 == "(" || $0 == ")" }).map(String.init)
        return Set(parts.filter { !$0.contains("*") && !$0.contains("…") && !["我","本人","家人","成员","自己"].contains($0) })
    }

    static func member(_ raw:String,among members:[String:String]) -> String? {
        let names = aliases(raw)
        let ids = members.keys.filter { id in
            !names.isDisjoint(with:aliases(members[id] ?? ""))
        }
        return ids.count == 1 ? ids.first : nil
    }

    private static func field(_ label:String,rows:[String]) -> String? {
        let indices = rows.indices.filter { rows[$0].hasPrefix(label) }
        guard indices.count == 1, let i = indices.first else { return nil }
        var value = String(rows[i].dropFirst(label.count)).trimmingCharacters(in:CharacterSet(charactersIn:":>›〉"))
        if value.isEmpty && i+1 < rows.count { value = rows[i+1] }
        return value.trimmingCharacters(in:CharacterSet(charactersIn:":>›〉"))
    }

    static func alipayKey(_ rows:[String],priorTransfer:Bool = false) -> String {
        let labels = ["交易订单号","支付宝交易号","交易号","订单号","交易单号"]
        let found = rows.indices.filter { i in labels.contains { rows[i].hasPrefix($0) } }
        guard found.count == 1, let i = found.first,
              let label = labels.first(where:{ rows[i].hasPrefix($0) }),
              let number = field(label,rows:rows),
              number.range(of:#"^20[0-9]{18,38}$"#,options:.regularExpression) != nil else { return "" }
        let end = rows[i].contains(number) ? i : i+1
        if end+1 < rows.count, rows[end+1].allSatisfy({ $0.isNumber }) { return "" }
        return priorTransfer ? priorTransferKey(number) : key(number,type:.expense)
    }

    private static func creationTime(_ rows:[String]) -> Date? {
        guard var value = field("创建时间",rows:rows) else { return nil }
        if !value.contains(":"), let i = rows.firstIndex(where:{ $0.hasPrefix("创建时间") }) {
            let next = rows[i].contains(value) ? i+1 : i+2
            if next < rows.count { value += rows[next] }
        }
        guard value.range(of:#"^20[0-9]{2}[-/.年][0-9]{2}[-/.月][0-9]{2}日?[0-9]{2}:[0-9]{2}:[0-9]{2}$"#,options:.regularExpression) != nil else { return nil }
        let numbers = value.filter(\.isNumber)
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = TimeZone(identifier:"Asia/Shanghai")
        f.dateFormat = "yyyyMMddHHmmss"
        f.isLenient = false
        guard let date = f.date(from:numbers), f.string(from:date) == numbers else { return nil }
        return date
    }

    // Prefer a labelled payment date. Never borrow a status-bar clock, order
    // creation time or the date of a promotion. A refund needs its own timestamp.
    static func applyPaymentTime(_ rows:[String], to bill:inout ParsedBill, now:Date = Date()) {
        let labels = bill.type == .refund ? ["退款成功时间","退款到账时间","退款时间","到账时间"] :
            ["支付成功时间","付款时间","支付时间","交易成功时间","交易时间","收款时间","到账时间"]
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = TimeZone(identifier:"Asia/Shanghai")
        f.isLenient = false
        for label in labels where rows.contains(where:{ $0.hasPrefix(label) }) {
            bill.ambiguousPaymentTime = true
            guard var value = field(label,rows:rows),
                  let i = rows.firstIndex(where:{ $0.hasPrefix(label) }) else { return }
            if !value.contains(":") {
                let j = rows[i].contains(value) ? i+1 : i+2
                if j < rows.count { value += rows[j] }
            }
            guard value.range(of:#"^20\d{2}[-/.年]\d{2}[-/.月]\d{2}日?\d{2}:\d{2}(:\d{2})?$"#,options:.regularExpression) != nil else { return }
            let digits = value.filter(\.isNumber)
            f.dateFormat = digits.count == 12 ? "yyyyMMddHHmm" : "yyyyMMddHHmmss"
            guard let date = f.date(from:digits), f.string(from:date) == digits, date <= now else { return }
            bill.created = date
            bill.ambiguousPaymentTime = false
            return
        }
    }

    static func isMemberDetail(_ rows:[String]) -> Bool {
        rows.contains(where:{ $0.contains("转出到余额") }) &&
            (rows.contains(where:{ $0.contains("账单详情") }) ||
             (rows.contains(where:{ $0.hasPrefix("账单备注") }) &&
              rows.contains(where:{ $0.hasPrefix("账单分类") }) &&
              rows.contains(where:{ $0.hasPrefix("创建时间") })))
    }

    // This specific Alipay detail represents a member's annotated withdrawal.
    // Unannotated balance movements and ordinary transfers stay out of expenses.
    static func memberExpense(_ raw:[String],now:Date = Date()) -> ParsedBill? {
        let rows = raw.filter { $0 != "反馈与投诉" }.map { row in
            row.hasPrefix("创建时间") || row.hasPrefix("账单分类")
                ? row.replacingOccurrences(of:"反馈与投诉",with:"") : row
        }
        guard isMemberDetail(rows), rows.filter({ $0 == "交易成功" }).count == 1,
              !rows.contains(where:{ row in ["已取消","关闭","失败","待支付","待付款","退款","支付消息","处理中"].contains(where:{ row.contains($0) }) }),
              field("转账说明",rows:rows) == "转出到余额", field("账单分类",rows:rows) == "账户存取",
              let created = creationTime(rows), created <= now,
              let note = field("账单备注",rows:rows), (1...80).contains(note.count),
              note != "无", note.range(of:#"\d{8,}"#,options:.regularExpression) == nil,
              !["订单号","创建时间","收起","展开","账单动态","添加备注","点击添加","暂无","转账","转出","转入","提现","还款","存钱","充值"].contains(where:{ note.contains($0) }),
              note.contains(where:{ $0.isLetter }) else { return nil }
        let amounts = rows.indices.filter { i in
            CaptureParser.find(#"^(?:-[¥]?|¥-)(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,9})\.[0-9]{2}元?$"#,in:rows[i]) != nil
        }
        guard amounts.count == 1, let index = amounts.first,
              let cents = Int(rows[index].filter(\.isNumber)), cents > 0 else { return nil }
        // A banner can obscure the header. Never treat text from that banner
        // as a member, or use the screenshot time for a previous day's payment.
        var member = unknownPayer
        if let heading = rows[..<index].lastIndex(where:{ $0.contains("账单详情") }) {
            let candidates = rows[(heading+1)..<index].compactMap { text -> String? in
                let name = text.replacingOccurrences(of:#"(?:20\d{2}[-/.年]\d{2}[-/.月]\d{2}日?|今天|昨天|前天)\d{2}:\d{2}(:\d{2})?$"#,with:"",options:.regularExpression)
                guard name.range(of:#"^[\p{L}\p{N}._·-]{1,24}(?:\([\p{L}\p{N}._·-]{1,24}\))?$"#,options:.regularExpression) != nil,
                      name.contains(where:{ $0.isLetter }) else { return nil }
                return name
            }
            if candidates.count == 1, let known = candidates.first { member = known }
        }
        guard member != unknownPayer || !alipayKey(rows).isEmpty else { return nil }
        return ParsedBill(channel:.alipay,type:.expense,amountCents:cents,merchant:note,paymentMethod:"支付宝小荷包",
            suggestedNote:note,confidence:0.98,orderKey:alipayKey(rows),priorTransfer:alipayKey(rows,priorTransfer:true),
            payerLabel:member,created:created)
    }
}


// This policy belongs to single-screen capture only. SMS, Apple Pay and
// general CSV reconciliation keep their own rules.
enum ScreenshotPolicy {
    static func dailyIndex(_ names:[String]) -> Int? {
        let matches = names.indices.filter { i in
            let name = names[i].filter { !$0.isWhitespace }
            return name == "日常消费" || name == "日常消费账户"
        }
        return matches.count == 1 ? matches.first : nil
    }
    static func isCharge(_ text:String) -> Bool {
        let s = text.filter { !$0.isWhitespace }
        return !s.contains("充电宝") && !s.contains("充电器") && !s.contains("充电线") &&
            ["元充电","充电桩","充电服务","充电费","汽车充电","电瓶车充电"].contains(where:{ s.contains($0) })
    }
    // Shortcuts' Extract Text from Image action drops the Vision boxes. Preserve
    // the reading order, joining only known label/value pairs. Without geometry
    // don't guess which of several different amounts should be posted.
    static func shortcutLines(_ data:Data) -> [OCRLine] {
        guard !data.isEmpty, data.count <= 32_768 else { return [] }
        let utf16 = data.starts(with:[0xff,0xfe]) || data.starts(with:[0xfe,0xff])
        guard let raw = String(data:data,encoding:utf16 ? .utf16 : .utf8),
              !raw.contains("\0"), !raw.contains("\u{FFFD}"),
              !BankTextParser.isSensitiveOrOTP(raw) else { return [] }
        let lines = raw.replacingOccurrences(of:"\u{FEFF}",with:"")
            .split(whereSeparator:{ $0.isNewline })
            .map { String($0).trimmingCharacters(in:.whitespaces) }
            .filter { !$0.isEmpty }
        guard (2...150).contains(lines.count), lines.allSatisfy({ $0.count <= 512 }) else { return [] }
        let labels:Set<String> = ["收款方全称","商户全称","收款方名称","商户名称","交易对方","收款方","商家名称",
                                  "商品说明","付款方式","支付方式","扣款方式","¥","￥","-¥","-￥"]
        var rows = [String]()
        for line in lines {
            if let last = rows.last, labels.contains(last) && !labels.contains(line) {
                rows[rows.count - 1] = last + line
            } else { rows.append(line) }
        }
        let money = Set(rows.compactMap { PaymentLayoutParser.paymentCents($0) })
        guard money.count == 1 else { return [] }
        let gap = min(0.055,0.94 / CGFloat(rows.count))
        return rows.enumerated().map { i,text in
            OCRLine(text:text,box:CGRect(x:0.15,y:0.96-CGFloat(i)*gap,width:0.7,height:gap*0.55))
        }
    }

    static func automaticBill(_ lines:[OCRLine]) -> ParsedBill? {
        let rows = CaptureParser.rows(lines)
        if PaymentOrder.isMemberDetail(rows) {
            guard let bill = PaymentOrder.memberExpense(rows), !bill.orderKey.isEmpty else { return nil }
            return bill
        }
        let text = rows.joined(separator:"|")
        let blocked = ["交易失败","交易取消","支付取消","付款取消","尚未支付","已关闭","未支付","等待付款","未付款","待扣费","支付待确认","待确认付款","待收款",
                       "等待支付","去付款","立即付款","立即支付","待扣款","付款中","支付中","退款失败","还款成功","提现成功","转账","提现到"]
        guard !blocked.contains(where:{ text.contains($0) }), !CaptureParser.needsReview(lines),
              var bill = PaymentLayoutParser.parse(lines), !bill.ambiguousPaymentTime, !bill.ambiguousRefundAmount, bill.type != .transfer else { return nil }
        // Never fall back to a list price when the actual payment contains
        // unparsed discount text or disagrees with the selected amount.
        for (index,row) in rows.enumerated() where bill.type != .refund && (row.contains("实付") || row.contains("实际支付")) {
            var actual = row
            if ["实付","实付款","实付金额","实际支付"].contains(row.trimmingCharacters(in:CharacterSet(charactersIn:":："))) {
                guard index + 1 < rows.count else { return nil }
                actual += rows[index + 1]
            }
            guard PaymentLayoutParser.paymentCents(actual) == bill.amountCents else { return nil }
        }
        let prices = rows.filter { CaptureParser.find(#"^[+\-−]?[¥￥]?\d+(?:,\d{3})*\.\d{2}元?$"#,in:$0) != nil }
        if bill.type != .refund && prices.count > 1 && !text.contains("实付") && bill.channel != .paperReceipt { return nil }
        if bill.type == .refund {
            guard !BankTextParser.isFailedOrPromo(text),
                  ["已退款","退款成功","已退回","退款到账","退款已到账","退款入账","退款已入账"].contains(where:{text.contains($0)}) else { return nil }
        }
        if bill.channel != .paperReceipt && bill.channel != .takeawayOrder &&
            !["支付成功","付款成功","交易成功","收款成功","已完成","已支付","已付款","已收款","已存入","实付","实际支付","退款","已退回"].contains(where:{ text.contains($0) }) {
            let method = ["付款方式","支付方式","扣款方式"].contains(where:{ text.contains($0) })
            let detail = ["账单详情","交易详情","收款方","交易单号","付款时间","交易时间","商品说明"].contains(where:{ text.contains($0) })
            guard method && detail else { return nil }
        }
        if bill.channel == .takeawayOrder && !["实付","已付款","已支付","已完成"].contains(where:{ text.contains($0) }) { return nil }
        // Avoid copying payment references or device numbers from the goods field to a shared note.
        if isCharge(bill.suggestedNote) {
            bill.suggestedNote = "充电"
        } else {
            bill.suggestedNote = bill.suggestedNote.replacingOccurrences(of:#"[A-Za-z0-9_-]*\d{6,}[A-Za-z0-9_-]*"#,with:"",options:.regularExpression)
        }
        return bill
    }
}

enum PaymentLayoutParser {
    private static let standardAnchors = [
        "支付成功", "付款成功", "付款方式", "支付方式", "扣款方式", "退款成功", "退款已到账", "退款已入账", "退款到账", "退款金额", "已退回",
        "账单详情", "交易单号", "商户单号", "收款方", "订单金额", "实付金额"
    ]

    private static let fallbackReceiptAnchors = [
        "实付款", "实付", "合计", "总计", "应收", "实收", "应付", "外卖订单",
        "配送费", "打包费", "餐盒费", "小票", "收银员", "找零", "下单时间", "订单编号"
    ]

    private static let transferKeywords = [
        "提现", "零钱通转入", "余额宝转入", "余额宝转出", "信用卡还款", "花呗还款", "转入小荷包", "转账到银行卡"
    ]

    private static let refundKeywords = ["退款", "已退回", "退货"]

    /// Quick check to drop accidental back-tap screenshots (chat, video, browser).
    static func isPaymentScreen(_ lines: [OCRLine]) -> Bool {
        let joined = lines.map(\.text).joined(separator: " ")
        if standardAnchors.contains(where: { joined.contains($0) }) {
            return true
        }
        let fallbackHits = fallbackReceiptAnchors.filter { joined.contains($0) }.count
        return fallbackHits >= 2
    }

    /// Two-tier parser:
    /// Tier 1: Standard WeChat/Alipay payment result & bill detail layouts (highest precision).
    /// Tier 2: Non-standard takeaway orders (Meituan/Ele.me), e-commerce orders, and photographed paper receipts.
    static func parse(_ rawLines: [OCRLine]) -> ParsedBill? {
        let lines = rawLines
            .map { OCRLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:"．",with:".")
                .replacingOccurrences(of:"收款方 全称",with:"收款方全称"), box: $0.box) }
            .filter { !$0.text.isEmpty }

        guard isPaymentScreen(lines) else { return nil }

        let joined = lines.map(\.text).joined(separator: " ")
        if standardAnchors.contains(where: { joined.contains($0) }) {
            let rows = CaptureParser.rows(lines)
            if PaymentOrder.isMemberDetail(rows) { return PaymentOrder.memberExpense(rows) }
            guard var bill = parseStandardPayment(lines:lines,joined:joined) else { return nil }
            if bill.type == .refund {
                guard !BankTextParser.isFailedOrPromo(joined) else { return nil }
                applyRefundAmount(rows,to:&bill)
            }
            if bill.type == .expense, bill.channel == .alipay ||
                (joined.contains("账单详情") && joined.contains("交易成功") && !joined.contains("微信")) {
                bill.orderKey = PaymentOrder.alipayKey(rows)
                bill.priorTransfer = PaymentOrder.alipayKey(rows,priorTransfer:true)
            }
            PaymentOrder.applyPaymentTime(rows,to:&bill)
            return bill
        }
        guard var bill = parseFallbackReceiptOrOrder(lines:lines,joined:joined) else { return nil }
        if bill.type == .refund {
            guard !BankTextParser.isFailedOrPromo(joined) else { return nil }
            applyRefundAmount(CaptureParser.rows(lines),to:&bill)
        }
        PaymentOrder.applyPaymentTime(CaptureParser.rows(lines),to:&bill)
        return bill
    }

    // MARK: - Tier 1: Standard WeChat / Alipay Screens

    private static func parseStandardPayment(lines: [OCRLine], joined: String) -> ParsedBill? {
        let channel = detectChannel(joined: joined)
        let txType = detectTransactionType(joined: joined)

        guard let (amountCents, amountLine) = extractPrimaryAmount(from: lines) else {
            return nil
        }

        let merchant = extractMerchant(from: lines, amountLine: amountLine, channel: channel)
        let paymentMethod = extractPaymentMethod(from: lines)
        let goodsNote = findAdjacentValue(forLabels: ["商品说明", "商品"], in: lines) ?? ""
        let suggestedNote = (goodsNote == merchant) ? "" : goodsNote

        var confidence = 0.65
        if !merchant.isEmpty && merchant != "未知商户" { confidence += 0.2 }
        if !paymentMethod.isEmpty { confidence += 0.15 }

        return ParsedBill(
            channel: channel,
            type: txType,
            amountCents: amountCents,
            merchant: merchant.isEmpty ? "未知商户" : merchant,
            paymentMethod: paymentMethod,
            suggestedNote: suggestedNote,
            confidence: min(confidence, 1.0)
        )
    }

    // MARK: - Tier 2: Takeaway Orders / E-commerce / Paper Receipts Fallback

    private static func parseFallbackReceiptOrOrder(lines: [OCRLine], joined: String) -> ParsedBill? {
        let isPaper = joined.contains("小票") || joined.contains("收银") || joined.contains("找零")
        let channel: PaymentChannel = isPaper ? .paperReceipt : .takeawayOrder
        let txType = detectTransactionType(joined: joined)

        // Prioritize explicit "实付款 / 实付 / 合计 / 总计 / 实收 / 应付" rows so discounts & delivery fees are ignored.
        let totalLabels = ["实付款", "实付", "实收", "合计", "总计", "应付金额", "应付"]
        var amountCents: Int?
        var amountLine: OCRLine?

        if let valueText = findAdjacentValue(forLabels: totalLabels, in: lines),
           let parsed = parseFirstMoneyCents(in: valueText) {
            amountCents = parsed
        } else if let (cents, line) = extractPrimaryAmount(from: lines) {
            amountCents = cents
            amountLine = line
        }

        guard let finalAmount = amountCents else { return nil }

        // Extract top-most shop/store header line for takeaway orders & receipts
        let merchant = extractFallbackMerchant(from: lines, amountLine: amountLine, isPaper: isPaper)
        let paymentMethod = extractPaymentMethod(from: lines)
        let itemNote = extractReceiptItemSummary(from: lines, merchant: merchant)

        return ParsedBill(
            channel: channel,
            type: txType,
            amountCents: finalAmount,
            merchant: merchant,
            paymentMethod: paymentMethod,
            suggestedNote: itemNote,
            confidence: 0.78
        )
    }

    private static func extractFallbackMerchant(from lines: [OCRLine], amountLine: OCRLine?, isPaper: Bool) -> String {
        if let explicit = findAdjacentValue(forLabels: ["商家", "店铺", "门店", "收款方"], in: lines) {
            return cleanMerchant(explicit)
        }
        // In takeaway orders and paper receipts, store name is near the top (high y in Vision coords)
        let skipWords = ["订单", "已完成", "等待", "配送", "美团外卖", "饿了么", "小票", "欢迎光临", "谢谢惠顾", "9:", "1", "2"]
        let topLines = lines
            .filter { $0.box.midY >= 0.62 }
            .sorted { $0.box.midY > $1.box.midY }

        for line in topLines {
            let t = cleanMerchant(line.text)
            if t.count >= 2 && t.count <= 22 && !skipWords.contains(where: { t.hasPrefix($0) }) && !t.contains("¥") && !t.contains("￥") {
                return t
            }
        }
        if let amountLine {
            let fallback = extractMerchant(from: lines, amountLine: amountLine, channel: isPaper ? .paperReceipt : .takeawayOrder)
            if !fallback.isEmpty { return fallback }
        }
        return isPaper ? "小票消费" : "外卖/订单消费"
    }

    private static func extractReceiptItemSummary(from lines: [OCRLine], merchant: String) -> String {
        let noise = ["实付", "合计", "总计", "配送费", "打包费", "餐盒费", "优惠", "满减", "找零", "收银", "时间", "单号", "支付", "付款", "小计", "数量", "单价"]
        let middleItems = lines
            .filter { $0.box.midY >= 0.25 && $0.box.midY <= 0.72 }
            .sorted { $0.box.midY > $1.box.midY }
            .map(\.text)
            .filter { t in
                t != merchant
                    && t.count >= 2 && t.count <= 18
                    && !t.contains("¥") && !t.contains("￥")
                    && Double(t.replacingOccurrences(of: ",", with: "")) == nil
                    && !noise.contains(where: { t.contains($0) })
            }
        let picked = Array(middleItems.prefix(2))
        return picked.isEmpty ? "" : picked.joined(separator: "、")
    }

    private static func detectChannel(joined: String) -> PaymentChannel {
        if joined.contains("微信支付") || joined.contains("零钱") || joined.contains("亲属卡") {
            return .wechatPay
        }
        if joined.contains("支付宝") || joined.contains("花呗") || joined.contains("小荷包") || joined.contains("余额宝") {
            return .alipay
        }
        if joined.contains("账单详情") || joined.contains("交易单号") {
            return .bankBill
        }
        return .unknown
    }

    private static func detectTransactionType(joined: String) -> TransactionType {
        let status = joined.replacingOccurrences(of:"申请退款",with:"").replacingOccurrences(of:"退款入口",with:"")
            .replacingOccurrences(of:"退款规则",with:"").replacingOccurrences(of:"退款/售后",with:"")
        if refundKeywords.contains(where: { status.contains($0) }) {
            return .refund
        }
        if transferKeywords.contains(where: { joined.contains($0) }) {
            return .transfer
        }
        if joined.contains("收款成功") || joined.contains("收入") || joined.contains("已存入") {
            return .income
        }
        return .expense
    }

    private static func parseFirstMoneyCents(in text: String) -> Int? {
        let regex = try? NSRegularExpression(pattern: #"[¥￥+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)"#)
        let ns = text as NSString
        guard let m = regex?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let numStr = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
        guard let val = Double(numStr), val > 0, val < 1_000_000 else { return nil }
        return Int((val * 100.0).rounded())
    }

    // The largest number on a partially refunded order is usually the purchase.
    // Never allow the generic receipt scorer to determine the amount of a credit.
    fileprivate static func applyRefundAmount(_ rows:[String],to bill:inout ParsedBill) {
        let fields = ["本次退款金额","实际退款金额","退款到账金额","实际退款","本次退款","退款金额","到账金额"]
        let statuses = ["退款成功","退款已到账","退款到账","退款已入账","退款入账","已退回","已退款"]
        let number = #"^[+−-]?¥?[+−-]?(?:\d{1,3}(?:,\d{3})+|\d{1,7})(?:\.\d{1,2})?元?$"#
        func amount(_ value:String) -> Int? {
            guard value.range(of:number,options:.regularExpression) != nil else { return nil }
            return parseFirstMoneyCents(in:value)
        }
        var explicit = Set<Int>(), standalone = Set<Int>()
        var unclear = false
        for (i,row) in rows.enumerated() {
            if let price = amount(row), row.contains("¥") || row.contains(".") || row.contains("元") {
                standalone.insert(price)
            }
            guard let label = (fields + statuses).first(where:{ row.hasPrefix($0) }) else { continue }
            var value = String(row.dropFirst(label.count)).trimmingCharacters(in:CharacterSet(charactersIn:":："))
            if fields.contains(label) {
                if value.isEmpty && i+1 < rows.count { value = rows[i+1] }
                if let price = amount(value) { explicit.insert(price) }
                else { unclear = true }
            } else if let price = amount(value) { explicit.insert(price) }
        }
        let purchase = ["实付","原付","原消费","实际支付","支付金额","付款金额","订单金额","交易金额","合计","总计","部分退款"]
        let hasPurchase = rows.contains { row in purchase.contains { row.contains($0) } }
        let options = explicit.isEmpty && !hasPurchase ? standalone : explicit
        if !unclear, options.count == 1, let value = options.first {
            bill.amountCents = value
        } else {
            bill.amountCents = 0
            bill.ambiguousRefundAmount = true
        }
    }

    // Both Vision and text-only shortcuts must agree on which rows can be prices.
    fileprivate static func paymentCents(_ text:String) -> Int? {
        let raw = text.filter { !$0.isWhitespace }
            .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:"．",with:".")
        let money = #"^(?:(?:实付金额|实付款|实付|实际支付|付款金额|支付金额|订单金额|交易金额|合计|总计|本次退款金额|实际退款金额|退款到账金额|退款金额|实际退款|本次退款|到账金额|退款成功|退款已到账|退款到账|退款已入账|已退回|已退款|收款金额|支付成功|付款成功)[:：]?)?[+-]?[¥￥]?[+-]?(?:\d{1,3}(?:,\d{3})+|\d{1,7})(?:\.\d{1,2})?元?$"#
        guard raw.range(of:money,options:.regularExpression) != nil,
              raw.contains(".") || raw.contains("¥") || raw.contains("￥") || raw.contains("元") ||
                raw.contains("付") || raw.contains("金额") || raw.hasPrefix("-") || raw.hasPrefix("+") else { return nil }
        return parseFirstMoneyCents(in:raw)
    }

    private static func extractPrimaryAmount(from lines: [OCRLine]) -> (Int, OCRLine)? {
        var bestCandidate: (cents: Int, score: Double, line: OCRLine)?

        for line in lines {
            guard let cents = paymentCents(line.text) else { continue }

            var score = Double(line.box.height) * 100.0
            let raw = line.text.filter { !$0.isWhitespace }
            if raw.contains("实付") || raw.contains("实际支付") { score += 18 }
            if line.text.contains("¥") || line.text.contains("￥") || line.text.hasPrefix("-") {
                score += 6.0
            }
            if line.box.midY >= 0.42 && line.box.midY <= 0.90 {
                score += 4.0
            }
            if abs(line.box.midX - 0.5) < 0.25 {
                score += 3.0
            }

            if bestCandidate == nil || score > bestCandidate!.score {
                bestCandidate = (cents, score, line)
            }
        }

        guard let winner = bestCandidate else { return nil }
        return (winner.cents, winner.line)
    }

    private static func extractMerchant(from lines: [OCRLine], amountLine: OCRLine, channel: PaymentChannel) -> String {
        let keys = ["收款方全称","商户全称","收款方名称","商户名称","交易对方","收款方","商家名称","商家"]
        let priority = lines.sorted { a,b in
            let left = keys.firstIndex(where:{ a.text.hasPrefix($0) }) ?? keys.count
            let right = keys.firstIndex(where:{ b.text.hasPrefix($0) }) ?? keys.count
            return left < right
        }
        if let value = findAdjacentValue(forLabels:keys,in:priority) {
            let candidate = cleanMerchant(value)
            if !["","全称","名称","详情","商户","商家","收款方","收款方全称","商户全称"].contains(candidate) {
                return candidate
            }
        }

        let candidatesAbove = lines
            .filter { $0.box.midY > amountLine.box.maxY && $0.box.midY < amountLine.box.maxY + 0.14 }
            .filter { line in
                let t = line.text
                return !["支付成功","付款成功","交易成功","退款","已退回","实付","已完成","账单详情","付款方式","商品说明","全称","交易详情","收款方","订单号"].contains(where:{ t.contains($0) }) && t.count >= 2 && t.contains(where:{ $0.isLetter })
            }
            .sorted { $0.box.midY < $1.box.midY }

        if let nearest = candidatesAbove.first {
            return cleanMerchant(nearest.text)
        }

        if let item = findAdjacentValue(forLabels:["商品说明"], in:lines), ScreenshotPolicy.isCharge(item) { return "充电服务" }
        return channel == .unknown ? "未知商户" : "\(channel.rawValue)消费"
    }

    private static func extractPaymentMethod(from lines: [OCRLine]) -> String {
        let methodLabels = ["付款方式", "支付方式", "扣款方式"]
        if let value = findAdjacentValue(forLabels: methodLabels, in: lines) {
            return value
        }
        let fallbackHints = ["小荷包", "亲属卡", "花呗", "零钱通", "零钱", "余额宝", "信用卡", "储蓄卡"]
        for line in lines {
            if fallbackHints.contains(where: { line.text.contains($0) }) {
                return line.text
            }
        }
        return ""
    }

    private static func findAdjacentValue(forLabels labels: [String], in lines: [OCRLine]) -> String? {
        let sortedLabels = labels.sorted { $0.count > $1.count }
        for labelLine in lines {
            guard let matchedKey = sortedLabels.first(where: { labelLine.text.hasPrefix($0) }),
                  let range = labelLine.text.range(of: matchedKey) else { continue }

            let suffix = labelLine.text[range.upperBound...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:>\t"))
            if !suffix.isEmpty && suffix != "全称" && suffix != "名称" {
                return suffix
            }

            let sameRow = lines
                .filter { $0.box.minX > labelLine.box.maxX - 0.02 && !["全称","名称","：",":"].contains($0.text) }
                .filter { abs($0.box.midY - labelLine.box.midY) < max(0.012,0.65 * max(labelLine.box.height,$0.box.height)) }
                .sorted { $0.box.minX < $1.box.minX }

            if let rightValue = sameRow.first {
                return rightValue.text.trimmingCharacters(in: CharacterSet(charactersIn: " >›〉→"))
            }
        }
        return nil
    }

    private static func cleanMerchant(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "付款给", with: "")
            .replacingOccurrences(of: "收款方", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ：:>›〉→-"))
    }
}

// The Shortcuts action accepts a single receipt only. Lists and unposted installments
// are reviewed separately in the app, without creating accounts during recognition.
enum CaptureParser {
    struct Payment {
        let bill: ParsedBill
        let clock: String?
    }
    struct Loan {
        let name: String
        let cents: Int
        let due: Date
        let principal: Int?
        var statedPeriods: Int? = nil

        func periods(monthly: Int) -> Int? {
            if let statedPeriods { return statedPeriods }
            guard let principal, principal > 0, monthly > 0 else { return nil }
            // Work in cents. Allow half a cent of rounding per payment.
            let whole = principal / monthly
            let remainder = principal % monthly
            let result = whole + (remainder > whole / 2 ? 1 : 0)
            return (1...600).contains(result) ? result : nil
        }
    }
    enum Result {
        case payments([Payment], skipped: Int)
        case loan(Loan)
        case unreadable
    }

    private static let labels = ["付款成功","支付成功","转入成功","转出成功","转账成功","退款成功","收款成功"]
    private static let failed = ["付款失败","支付失败","交易关闭","转入失败","已取消","待付款","待支付","退款中"]
    private static let decimal = #"(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,10})[.][0-9]{2}"#
    private static let time = #"(?<![0-9])(?:[01][0-9]|2[0-3]):[0-5][0-9](?![0-9])"#
    private static func clean(_ s: String) -> String {
        s.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
            .replacingOccurrences(of:"·",with:".").replacingOccurrences(of:"￥",with:"¥")
            .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:"–",with:"-")
    }
    static func find(_ pattern:String, in s:String) -> String? {
        guard let range = s.range(of:pattern,options:.regularExpression) else { return nil }
        return String(s[range])
    }
    private static func cents(_ s: String) -> Int? {
        guard let value = Int(s.filter { $0.isASCII && $0.isNumber }), (1..<1_000_000_000_000).contains(value) else { return nil }
        return value
    }
    private static func isLoan(_ text:String) -> Bool {
        ["还款日","未还本金","最近应还","本期应还","下期应还","每月应还","应还款","待还款","我的贷款"].contains { text.contains($0) }
    }
    private static func isTransfer(_ text:String) -> Bool {
        ["转入","转出","转账成功","账户互转"].contains { text.contains($0) }
    }
    static func needsReview(_ lines:[OCRLine]) -> Bool {
        let text = rows(lines)
        let all = text.joined()
        return isLoan(all) || isTransfer(all) || all.contains("支付消息") ||
            failed.contains(where:{ all.contains($0) }) ||
            text.filter { s in labels.contains(where:{ s.contains($0) }) }.count > 1
    }
    static func rows(_ lines:[OCRLine]) -> [String] {
        let sorted = lines.sorted { $0.box.midY > $1.box.midY }
        var grouped = [[OCRLine]]()
        for line in sorted where !line.text.isEmpty {
            if let prev = grouped.last?.first,
               abs(line.box.midY - prev.box.midY) < 0.55 * max(line.box.height,prev.box.height) {
                let last = grouped.count - 1
                grouped[last].append(line)
            } else { grouped.append([line]) }
        }
        return grouped.map { row in
            row.sorted { $0.box.minX < $1.box.minX }.map { clean($0.text) }.joined()
        }
    }

    private static func loan(_ rows:[String]) -> Loan? {
        let all = rows.joined(separator:"|").replacingOccurrences(of:#"(?<=[.][0-9]{2})(?=20[0-9]{2}[-./年一])"#,with:"|",options:.regularExpression)
        // Restrict the value to the next-repayment label. Never select the largest number.
        let duePattern = #"(?:最近应还|本期应还|下期应还|每月应还)[(元)¥:|Ooⓘi]{0,10}(?:(?:最近)?还款日[:|]*)?[¥|]*"# + decimal + #"(?![0-9])"#
        let datePattern = #"20[0-9]{2}[-./年一][0-9]{1,2}[-./月一][0-9]{1,2}(?![0-9])"#
        guard let value = find(duePattern,in:all), let amount = cents(value) else { return nil }
        let labeledDate = find(#"还款日[:|]*"# + datePattern,in:all)
        let near = String(all[(all.range(of:value)?.upperBound ?? all.endIndex)...].prefix(36))
        guard let date = find(datePattern,in:labeledDate ?? near) else { return nil }
        // OCR may use the Chinese numeral 一 as a dash. Character.isNumber also accepts it.
        let ymd = date.split { !$0.isASCII || !$0.isNumber }.compactMap { Int($0) }
        let c = Calendar.current
        guard ymd.count == 3, let due = c.date(from:DateComponents(year:ymd[0],month:ymd[1],day:ymd[2])),
              [c.component(.year,from:due),c.component(.month,from:due),c.component(.day,from:due)] == ymd else { return nil }
        let principalPattern = #"(?:未还本金|剩余本金|本金余额)(?:总计)?[(元)¥:|]*"# + decimal + #"(?![0-9])"#
        let balances = Set(rows.compactMap { find(principalPattern,in:$0).flatMap(cents) })
        let counts = Set(rows.compactMap { row -> Int? in
            guard let label = find(#"(?:剩余期数|剩余还款期数|剩余期次|还剩|剩余(?=[0-9]{1,3}期))[(期):|]*[0-9]{1,3}(?![0-9./])"#,in:row),
                  let n = Int(label.filter { $0.isASCII && $0.isNumber }), (1...600).contains(n) else { return nil }
            return n
        })
        // Avoid mixing a product's payment with a portfolio total or a different loan.
        let ambiguous = balances.count > 1 || counts.count > 1
        let principal = ambiguous ? nil : find(principalPattern,in:all).flatMap(cents)
        let name = ["车贷","房贷","场景消费贷","消费贷"].first(where:{ all.contains($0) }) ?? "贷款还款"
        return Loan(name:name,cents:amount,due:due,principal:principal,statedPeriods:ambiguous ? nil : counts.first)
    }

    static func feedDate(_ day:String?,_ time:String?,now:Date) -> Date? {
        var c = Calendar(identifier:.gregorian)
        c.timeZone = TimeZone(identifier:"Asia/Shanghai")!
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
                if parts.count == 2 && exact > start {
                    guard let previous = c.date(byAdding:.year,value:-1,to:exact),
                          c.component(.day,from:previous) == d else { return nil }
                    exact = previous
                }
                start = exact
            }
        }
        let t = (time ?? "").split(separator:":").compactMap { Int($0) }
        if t.count < 2 { return day == nil || c.isDate(start,inSameDayAs:now) ? now : start }
        return c.date(bySettingHour:t[0],minute:t[1],second:t.count > 2 ? t[2] : 0,of:start)
    }

    // Dates are accepted as headings or next to a message clock, never from
    // amounts, footer promotions, an order number, or another receipt's fields.
    private static let dayToken = #"(?:今天|昨天|前天|(?:20\d{2}[-/.年])?\d{1,2}[-/月]\d{1,2}日?|20\d{2}\.\d{1,2}\.\d{1,2})"#
    private static func feedClock(_ s:String) -> String? {
        if let t = find(time,in:s) { return t }
        // OCR joins the day and the hour, for example 2025-01-0109:15.
        if let joined = find(dayToken + #"(?:[01]\d|2[0-3]):[0-5]\d$"#,in:s) {
            return String(joined.suffix(5))
        }
        return nil
    }

    static func parse(_ lines:[OCRLine],now:Date = Date()) -> Result {
        let items = rows(lines)
        if PaymentOrder.isMemberDetail(items) {
            guard let bill = PaymentOrder.memberExpense(items) else { return .unreadable }
            return .payments([Payment(bill:bill,clock:nil)],skipped:0)
        }
        let all = items.joined(separator:"|")
        if isLoan(all) {
            if let plan = loan(items) { return .loan(plan) }
            return .unreadable
        }
        let anchors = items.indices.filter { i in (labels + failed).contains(where: { items[i].contains($0) }) }
        let feed = isTransfer(all) || anchors.count > 1 || all.contains("支付消息") || anchors.contains { i in
            i > 0 && find(time,in:items[i-1]) != nil
        }
        let refundDetail = all.contains("退款") && !all.contains("支付消息") &&
            (all.contains("账单详情") || all.contains("退款详情") || all.contains("退款金额"))
        if !feed || refundDetail {
            guard !failed.contains(where:{all.contains($0)}), let single = PaymentLayoutParser.parse(lines) else { return .unreadable }
            return .payments([Payment(bill:single,clock:nil)],skipped:0)
        }
        var results = [Payment]()
        var heading:String?
        for (offset, i) in anchors.enumerated() {
            let start = offset == 0 ? 0 : anchors[offset-1]+1
            let end = offset+1 < anchors.count ? anchors[offset+1] : items.count
            let previous = items[max(start,i-4)..<i]
            if let separator = previous.last(where:{ find("^"+dayToken+"$",in:$0) != nil }) {
                heading = separator
            }
            guard let label = labels.first(where:{ items[i].contains($0) }) else { continue }
            let stampIndex = previous.indices.last(where:{ feedClock(items[$0]) != nil }) ?? i
            let stamp = stampIndex < i ? feedClock(items[stampIndex]) : nil
            let prefix = stamp.map { items[stampIndex].components(separatedBy:$0)[0] } ?? ""
            let inline = find(dayToken+"$",in:prefix)
            if inline != nil { heading = nil }
            let joinedName = String(prefix.dropLast(inline?.count ?? 0))
            let prior = items[max(start,stampIndex-3)..<stampIndex].last {
                $0.count >= 2 && find(#"[\p{L}]"#,in:$0) != nil && find("^"+dayToken+"$",in:$0) == nil
            }
            let fallback = label.contains("转") ? "账户互转" : ""
            let raw = joinedName.isEmpty ? (prior ?? fallback) : joinedName
            let name = raw.trimmingCharacters(in:CharacterSet(charactersIn:".…•>"))
            guard !name.isEmpty, !["支付消息","查看详","红包","付款方式","支付方式","奖励","服务消息"].contains(where:{name.contains($0)}) else { continue }
            let block = items[i..<end]
            if label == "退款成功" && BankTextParser.isFailedOrPromo(block.joined()) { continue }
            let pattern = "^[-+]?¥?" + decimal + "元?$"
            var amount: Int?
            var priceArea = ""
            for token in block.prefix(3) {
                if ["详情","查看","奖励","方式","红包","余额","优惠","领取"].contains(where:{ token.contains($0) }) { break }
                priceArea += token.replacingOccurrences(of:label,with:"")
                if let price = find(pattern,in:priceArea) { amount = cents(price); break }
            }
            guard let amount else { continue }
            let method = block.first(where:{ $0.contains("付款方式") || $0.contains("支付方式") })?
                .replacingOccurrences(of:#"^.*?(?:付款|支付)方式:?"#,with:"",options:.regularExpression) ?? ""
            let kind: TransactionType
            if label.contains("转") || name == "转账" || isTransfer(name) || (anchors.count == 1 && isTransfer(all)) { kind = .transfer }
            else if label == "退款成功" { kind = .refund }
            else if label == "收款成功" { kind = .income }
            else { kind = .expense }
            var bill = ParsedBill(channel:all.contains("支付宝") || all.contains("支付消息") ? .alipay : .unknown,
                                  type:kind,amountCents:amount,merchant:name,paymentMethod:method,
                                  suggestedNote:kind == .transfer ? label : "",confidence:0.9)
            if kind == .refund { PaymentLayoutParser.applyRefundAmount(Array(block),to:&bill) }
            if anchors.count == 1, bill.channel == .alipay, kind == .expense {
                bill.orderKey = PaymentOrder.alipayKey(items)
                bill.priorTransfer = PaymentOrder.alipayKey(items,priorTransfer:true)
            }
            if anchors.count == 1 { PaymentOrder.applyPaymentTime(items,to:&bill,now:now) }
            else { PaymentOrder.applyPaymentTime(Array(block),to:&bill,now:now) }
            if bill.created == nil, !bill.ambiguousPaymentTime, let day = inline ?? heading {
                if let stamp, let date = feedDate(day,stamp,now:now), date <= now { bill.created = date }
                else { bill.ambiguousPaymentTime = true }
            }
            results.append(Payment(bill:bill,clock:stamp))
        }
        return results.isEmpty ? .unreadable : .payments(results,skipped:anchors.count-results.count)
    }
}
