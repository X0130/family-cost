import Foundation

/// Stores the last 10 incoming bank SMS/email automation payloads for instant on-device diagnostics.
struct SMSDebugLogEntry: Codable, Identifiable {
    let id: String
    let timestamp: Int64
    let rawPreview: String
    let outcome: String
}

enum SMSDebugLogStore {
    private static let key = "fc_sms_debug_logs_v1"

    static func append(raw: String, outcome: String) {
        let store = UserDefaults(suiteName: "group.com.familycost.i4trial") ?? .standard
        var list = fetch()
        let entry = SMSDebugLogEntry(
            id: UUID().uuidString,
            timestamp: Int64(Date().timeIntervalSince1970),
            rawPreview: String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
            outcome: outcome
        )
        list.insert(entry, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        if let data = try? JSONEncoder().encode(list) {
            store.set(data, forKey: key)
        }
    }

    static func fetch() -> [SMSDebugLogEntry] {
        let store = UserDefaults(suiteName: "group.com.familycost.i4trial") ?? .standard
        guard let data = store.data(forKey: key),
              let list = try? JSONDecoder().decode([SMSDebugLogEntry].self, from: data) else {
            return []
        }
        return list
    }

    static func clear() {
        let store = UserDefaults(suiteName: "group.com.familycost.i4trial") ?? .standard
        store.removeObject(forKey: key)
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
        "入账", "转入", "代发", "工资", "退款", "退货", "转出", "转账", "还款", "人民币", "RMB"
    ]

    static func parse(content raw: String, sender: String? = nil) -> ParsedBill? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard actionAnchors.contains(where: { text.contains($0) }) else { return nil }

        // Avoid verification codes / marketing promos
        if text.contains("验证码") || text.contains("动态密码") || text.contains("额度可申请") {
            return nil
        }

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

        let txType = detectType(in: text)
        let merchant = extractMerchant(from: text, bank: bank)
        let note = "短信/邮件自动记账"

        return ParsedBill(
            channel: .bankBill,
            type: txType,
            amountCents: amountCents,
            merchant: merchant,
            paymentMethod: paymentMethod,
            suggestedNote: note,
            confidence: 0.95
        )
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

    /// 5-tier card last-4 extractor:
    /// Never grabs BIN prefixes (e.g. 6225 in 6225****8821) or dates/years (e.g. 2026年).
    private static func extractCardLast4(from text: String) -> String {
        let patterns = [
            // 1) Full masked card number: 6225****8821 or 621483******8821 -> always capture trailing 4 digits
            #"\d{4,6}\s*[*＊]{2,10}\s*(\d{4})(?!\d)"#,
            // 2) Explicit tail keywords: 尾号8821, 尾号为*8821, 尾号(8821), 尾号：8821
            #"(?:尾号|末尾|后四位|后4位)\s*[为是:：(\（【\[*＊\s]{0,4}(\d{4})(?!\d|[年月日时分秒])"#,
            // 3) Account/Card followed by 1+ asterisks: 您账户*8821, 卡号**8821, 招行*8821
            #"(?:账户|卡号|储蓄卡|信用卡|借记卡|一卡通|招行卡?|银行卡)\s*[为是:：]?\s*[*＊]{1,8}(\d{4})(?!\d|[年月日时分秒])"#,
            // 4) Account/Card followed directly by exact 4 digits (not longer card number, not asterisks, not date)
            #"(?:账户|卡号|储蓄卡|信用卡|借记卡|一卡通)\s*[为是:：(\（]?\s*(\d{4})(?!\d|[*＊]|[年月日时分秒\-:/])"#,
            // 5) Fallback masked digits: *8821 or ****8821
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
        // Strip balance/limit clauses, dates/times, and card numbers so they can never be parsed as amounts
        let cleaned = stripNoiseForAmount(from: text)

        let patterns = [
            #"(?:人民币|RMB|CNY|支出|支取|消费|扣款|快捷支付|网上支付|支付|交易|入账|转入|代发|退款|退货|转出|转账|金额|¥|￥)\s*[:：]?\s*[+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)\s*元?(?![年月日时分秒])"#,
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
        if text.contains("还款") || text.contains("信用卡还") || text.contains("提现") {
            return .transfer
        }
        if text.contains("工资") || text.contains("代发") || text.contains("他行转入") || text.contains("转入") || text.contains("入账") || text.contains("收入") || text.contains("存入") {
            return .income
        }
        return .expense
    }

    private static func extractMerchant(from text: String, bank: String) -> String {
        let patterns = [
            #"(?:商户名称|商户|收款方|交易对方|付方)\s*[：:【\[]?\s*([^，。,；;\s】\])）]{2,22})"#,
            #"元?\s*[（(]([^）)，。,；;]{2,22})[）)]"#,
            #"(?:财付通|微信支付|支付宝|美团|京东|拼多多)[\-—(（]([^，。,；;)）]{2,18}?)(?:快捷支付|网上支付|消费|支出|扣款|人民币|RMB|$)"#,
            #"(?:在|向)\s*([^，。,；;\s]{2,20}?)(?:快捷支付|网上支付|消费|支出|扣款|转账|人民币|RMB)"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: text) {
                let candidate = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: " ：:()-（）【】"))
                let isNumeric = candidate.allSatisfy { $0.isNumber || $0 == "*" || $0 == "＊" }
                if !candidate.isEmpty && !isNumeric && !candidate.contains("人民币") && !candidate.contains("余额") && !candidate.contains("尾号") && !candidate.contains("账户") {
                    return candidate
                }
            }
        }
        if text.contains("支付宝") { return "支付宝消费" }
        if text.contains("财付通") || text.contains("微信") { return "微信支付消费" }
        return bank.isEmpty ? "银行卡消费" : "\(bank)消费"
    }
}
