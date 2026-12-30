import Foundation

/// Stores the last 10 masked incoming bank SMS/email automation events for on-device diagnostics.
/// OTP/verification messages are strictly rejected before logging; all 4+ digit runs are masked.
struct SMSDebugLogEntry: Codable, Identifiable {
    let id: String
    let timestamp: Int64
    let rawPreview: String
    let outcome: String
}

enum SMSDebugLogStore {
    private static let key = "fc_sms_debug_logs_v1"
    private static var settings: UserDefaults {
        #if FAMILY_TESTFLIGHT
        return .standard
        #else
        return UserDefaults(suiteName: "group.com.familycost.i4trial") ?? .standard
        #endif
    }

    static func append(raw: String, outcome: String) {
        if BankTextParser.isSensitiveOrOTP(raw) { return }
        let store = settings
        var list = fetch()
        let masked = maskDigits(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let entry = SMSDebugLogEntry(
            id: UUID().uuidString,
            timestamp: Int64(Date().timeIntervalSince1970),
            rawPreview: String(masked.prefix(120)),
            outcome: outcome
        )
        list.insert(entry, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        if let data = try? JSONEncoder().encode(list) {
            store.set(data, forKey: key)
        }
    }

    static func fetch() -> [SMSDebugLogEntry] {
        let store = settings
        guard let data = store.data(forKey: key),
              let list = try? JSONDecoder().decode([SMSDebugLogEntry].self, from: data) else {
            return []
        }
        return list
    }

    static func clear() {
        let store = settings
        store.removeObject(forKey: key)
    }

    private static func maskDigits(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\d{4,}"#) else { return input }
        return regex.stringByReplacingMatches(
            in: input,
            range: NSRange(input.startIndex..., in: input),
            withTemplate: "****"
        )
    }
}

/// Parses Chinese bank transaction SMS and real-time bank email alerts
/// for 100% zero-touch background accounting via iOS Shortcuts "Message" / "Email" automations.
enum BankTextParser {
    private static let bankNames = [
        "招商银行", "招行", "工商银行", "工行", "建设银行", "建行", "农业银行", "农行",
        "中国银行", "中行", "交通银行", "交行", "邮储银行", "邮政储蓄", "中信银行",
        "广发银行", "浦发银行", "兴业银行", "民生银行", "光大银行", "平安银行", "华夏银行", "北京银行", "上海银行"
    ]

    private static let actionAnchors = [
        "消费", "支出", "支取", "扣款", "支付", "快捷支付", "网上支付", "银联",
        "入账", "转入", "代发", "工资", "退款", "退货", "退回", "转出", "转账", "还款", "人民币", "RMB"
    ]

    private static let sensitiveOTPKeywords = [
        "验证码", "动态密码", "动态口令", "校验码", "短信码", "切勿泄露", "请勿泄露", "不要告诉他人", "OTP"
    ]

    private static let failedOrPromoKeywords = [
        "支付失败", "交易失败", "扣款失败", "未扣款", "余额不足", "未能完成", "密码错误",
        "额度可申请", "分期享", "最高减", "领券", "抽奖", "账单已出", "本期应还"
    ]

    static func isSensitiveOrOTP(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return sensitiveOTPKeywords.contains { lower.contains($0.lowercased()) }
    }

    static func isFailedOrPromo(_ text: String) -> Bool {
        let isRefundNotice = text.contains("退款") || text.contains("退货") || text.contains("已退回") || text.contains("并退回")
        if isRefundNotice { return false }

        if failedOrPromoKeywords.contains(where: { text.contains($0) }) {
            return true
        }
        if let regex = try? NSRegularExpression(pattern: #"满\s*\d+(?:\.\d+)?\s*(?:元)?\s*(?:立)?减\s*\d+"#),
           regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return true
        }
        return false
    }

    static func parse(content raw: String, sender: String? = nil) -> ParsedBill? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if isSensitiveOrOTP(text) || isFailedOrPromo(text) {
            return nil
        }
        guard actionAnchors.contains(where: { text.contains($0) }) else { return nil }

        guard let amountCents = extractAmountCents(from: text) else { return nil }

        let bank = detectBank(in: text, sender: sender)
        let last4 = extractCardLast4(from: text)
        let paymentMethod: String
        if !bank.isEmpty && !last4.isEmpty {
            paymentMethod = "\(bank)(\(last4))"
        } else if !last4.isEmpty {
            paymentMethod = "尾号\(last4)"
        } else if !bank.isEmpty {
            paymentMethod = bank
        } else {
            paymentMethod = "银行卡"
        }

        let payApp = detectPayApp(in: text)
        let txType = detectType(in: text)
        let merchant = extractMerchant(from: text, bank: bank, payApp: payApp)
        let note: String
        if let payApp {
            note = "通过\(payApp)付款"
        } else {
            note = "银行短信自动记账"
        }

        // If SMS includes post-transaction balance (e.g. "余额65.64" vs "余额65.63"),
        // build a unique event ID so two consecutive real same-amount transactions in the same minute are BOTH kept!
        var eventId: String? = nil
        if let balCents = extractPostBalanceCents(from: text) {
            let tailTag = last4.isEmpty ? "card" : last4
            eventId = "order:sms_\(tailTag)_\(amountCents)_\(balCents)"
        }

        return ParsedBill(
            channel: payApp == "支付宝" ? .alipay : (payApp == "微信支付" ? .wechatPay : .bankBill),
            type: txType,
            amountCents: amountCents,
            merchant: merchant,
            paymentMethod: paymentMethod,
            suggestedNote: note,
            externalEventId: eventId,
            confidence: 0.95
        )
    }

    private static func detectPayApp(in text: String) -> String? {
        if text.contains("支付宝") { return "支付宝" }
        if text.contains("微信支付") || text.contains("微信转账") || text.contains("财付通") { return "微信支付" }
        if text.contains("云闪付") { return "云闪付" }
        if text.contains("美团支付") { return "美团支付" }
        if text.contains("京东支付") { return "京东支付" }
        return nil
    }

    private static func detectBank(in text: String, sender: String?) -> String {
        for name in bankNames where text.contains(name) {
            return name
        }
        if let sender {
            if sender.contains("95555") { return "招商银行" }
            if sender.contains("95588") { return "工商银行" }
            if sender.contains("95533") { return "建设银行" }
            if sender.contains("95599") { return "农业银行" }
            if sender.contains("95566") { return "中国银行" }
            if sender.contains("95559") { return "交通银行" }
            if sender.contains("95580") { return "邮储银行" }
        }
        return ""
    }

    private static func extractPostBalanceCents(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:余额|可用余额|当前余额|活期余额)\s*(?:为|是|:|：|人民币|RMB)?\s*(\d{1,9}(?:,\d{3})*(?:\.\d{1,2})?)"#,
            options: .caseInsensitive
        ),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        let cleaned = String(text[r]).replacingOccurrences(of: ",", with: "")
        guard let val = Double(cleaned) else { return nil }
        return Int((val * 100.0).rounded())
    }

    private static func extractCardLast4(from text: String) -> String {
        let patterns = [
            #"\d{4,6}\s*[*＊]{2,10}\s*(\d{4})(?!\d)"#,
            #"(?:尾号|末尾|后四位|后4位)\s*[为是:：(\（【\[*＊\s]{0,4}(\d{4})(?!\d|[年月日时分秒])"#,
            #"(?:账户|卡号|储蓄卡|信用卡|借记卡|一卡通|招行卡?|银行卡)\s*[为是:：]?\s*[*＊]{1,8}(\d{4})(?!\d|[年月日时分秒])"#,
            #"(?:账户|卡号|储蓄卡|信用卡|借记卡|一卡通)\s*[为是:：(\（]?\s*(\d{4})(?!\d|[*＊]|[年月日时分秒\-:/])"#,
            #"[*＊]{1,8}(\d{4})(?!\d|[年月日时分秒])"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        return ""
    }

    private static func extractAmountCents(from text: String) -> Int? {
        let cleaned = stripNoiseForAmount(from: text)

        let patterns = [
            #"(?:人民币|RMB|CNY|支出|支取|消费|扣款|快捷支付|网上支付|支付|交易|入账|转入|代发|退款|退货|退回|转出|转账|金额|¥|￥)\s*[:：]?\s*[+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)\s*元?(?![年月日时分秒])"#,
            #"(\d{1,7}(?:,\d{3})*\.\d{2})\s*元?"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
               let m = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: cleaned) {
                let numStr = String(cleaned[range]).replacingOccurrences(of: ",", with: "")
                if let val = Double(numStr), val > 0, val < 1_000_000 {
                    return Int((val * 100.0).rounded())
                }
            }
        }
        return nil
    }

    private static func stripNoiseForAmount(from text: String) -> String {
        let noisePatterns = [
            #"(?:余额|可用余额|当前余额|可用额度|剩余额度|活期余额)\s*(?:为|是|:|：|人民币|RMB)?\s*[\d,\.]+\s*元?"#,
            #"\d{4,6}\s*[*＊]{2,10}\s*\d{4}"#,
            #"(?:尾号|末尾|后四位|后4位|账户|卡号)\s*[为是:：(\（【\[*＊]{0,4}\d{4}"#,
            #"\d{4}[年\-/]\d{1,2}[月\-/]\d{1,2}日?"#,
            #"\d{1,2}月\d{1,2}日"#,
            #"\d{1,2}:\d{2}(?::\d{2})?"#
        ]
        var result = text
        for p in noisePatterns {
            if let regex = try? NSRegularExpression(pattern: p, options: .caseInsensitive) {
                result = regex.stringByReplacingMatches(
                    in: result,
                    range: NSRange(result.startIndex..., in: result),
                    withTemplate: " "
                )
            }
        }
        return result
    }

    private static func detectType(in text: String) -> TransactionType {
        if text.contains("退款") || text.contains("退货") || text.contains("退回") {
            return .refund
        }
        if text.contains("信用卡还款") || text.contains("花呗还款") || text.contains("还款") || text.contains("提现") || text.contains("余额宝转") || text.contains("零钱通转") {
            return .transfer
        }
        if text.contains("工资") || text.contains("代发") || text.contains("他行转入") || text.contains("转入") || text.contains("入账") || text.contains("收入") || text.contains("存入") {
            return .income
        }
        return .expense
    }

    private static func extractMerchant(from text: String, bank: String, payApp: String?) -> String {
        // 1) Multi-tier channel prefix:
        //    "在支付宝-**瑜快捷支付0.01元" -> "支付宝 · **瑜"
        //    "在支付宝-支付宝-转账-**瑜快捷支付0.01元" -> "支付宝转账 · **瑜"
        //    "在财付通-微信支付-微信转账快捷支付0.01元" -> "微信转账"
        //    "在财付通-微信支付-示例停车平台快捷支付10.00元" -> "示例停车平台"
        if let regex = try? NSRegularExpression(
            pattern: #"(?:财付通|微信支付|支付宝|银联)(?:[\-—]+(?:微信支付|支付宝|快捷支付|财付通))*[\-—]+([^，。,；;\s)）]+?)(?:快捷支付|网上支付|消费|支出|扣款|退款|退货|人民币|RMB|\d+\.\d{2}|$)"#
        ),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           m.numberOfRanges >= 2,
           let range = Range(m.range(at: 1), in: text) {
            let rawSegment = String(text[range])
            let parts = rawSegment
                .split(whereSeparator: { $0 == "-" || $0 == "—" })
                .map { cleanMerchantToken(String($0)) }
                .filter { !$0.isEmpty }

            let isTransferAction = parts.contains("转账")
            let terminal = parts.last(where: { $0 != "转账" && isValidMerchantCandidate($0) })
                ?? cleanMerchantToken(rawSegment)

            if isValidMerchantCandidate(terminal) {
                let isMaskedPerson = terminal.contains("*") || terminal.contains("＊")
                if isTransferAction, let app = payApp {
                    return "\(app)转账 · \(terminal)"
                }
                if isMaskedPerson, let app = payApp {
                    return "\(app) · \(terminal)"
                }
                return terminal
            }
        }

        // 2) Standard merchant labels and parentheses
        let patterns = [
            #"(?:商户名称|商户|收款方|交易对方|付方)\s*[：:【\[]?\s*([^，。,；;\s】\])）]{2,24})"#,
            #"元?\s*[（(]([^）)，。,；;]{2,24})[）)]"#,
            #"(?:在|向)\s*([^，。,；;\s]{2,24}?)(?:快捷支付|网上支付|消费|支出|扣款|退款|转账|人民币|RMB)"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: text) {
                let raw = String(text[range])
                let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "—" }).map { cleanMerchantToken(String($0)) }
                let picked = parts.last(where: { isValidMerchantCandidate($0) }) ?? cleanMerchantToken(raw)
                if isValidMerchantCandidate(picked) {
                    return picked
                }
            }
        }
        if let payApp { return "\(payApp)消费" }
        return bank.isEmpty ? "银行卡消费" : "\(bank)消费"
    }

    private static func cleanMerchantToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: " ：:()-（）【】—"))
    }

    private static func isValidMerchantCandidate(_ s: String) -> Bool {
        guard s.count >= 2 else { return false }
        let isNumeric = s.allSatisfy { $0.isNumber || $0 == "*" || $0 == "＊" || $0 == "." }
        if isNumeric { return false }
        let banned = ["人民币", "余额", "尾号", "账户", "微信支付", "财付通", "支付宝", "快捷支付", "银联"]
        return !banned.contains(where: { s == $0 || s.contains("人民币") || s.contains("余额") })
    }
}
