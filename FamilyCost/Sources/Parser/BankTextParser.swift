import Foundation

/// Parses Chinese bank transaction SMS and real-time bank email alerts
/// for 100% zero-touch background accounting via iOS Shortcuts "Message" / "Email" automations.
enum BankTextParser {
    private static let bankNames = [
        "招商银行", "招行", "工商银行", "工行", "建设银行", "建行", "农业银行", "农行",
        "中国银行", "中行", "交通银行", "交行", "邮储银行", "邮政储蓄", "中信银行",
        "广发银行", "浦发银行", "兴业银行", "民生银行", "光大银行", "平安银行", "华夏银行", "北京银行", "上海银行"
    ]

    private static let actionAnchors = [
        "消费", "支出", "支取", "扣款", "快捷支付", "网上支付", "银联消费", "入账", "转入", "代发", "工资", "退款", "退货", "转出", "转账", "还款", "人民币", "RMB"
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
        let note = "短信/邮件无感入账"

        return ParsedBill(
            channel: .bankBill,
            type: txType,
            amountCents: amountCents,
            merchant: merchant,
            paymentMethod: paymentMethod,
            suggestedNote: note,
            confidence: 0.90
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

    private static func extractCardLast4(from text: String) -> String {
        let patterns = [
            #"(?:尾号|末尾|后四位|卡号[*＊]*|账户[*＊]*)\s*[为是]?\s*(\d{4})"#,
            #"[*＊]{2,4}(\d{4})"#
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
        let patterns = [
            #"(?:人民币|RMB|CNY|支出|消费|扣款|入账|退款|转出|金额|¥|￥)\s*[:：]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)\s*元?"#,
            #"(\d{1,7}(?:,\d{3})*\.\d{2})\s*元"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: text) {
                let cleaned = String(text[range]).replacingOccurrences(of: ",", with: "")
                if let val = Double(cleaned), val > 0, val < 1_000_000 {
                    return Int((val * 100.0).rounded())
                }
            }
        }
        return nil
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
            #"(?:商户|收款方|交易对方)\s*[：:【\[]?\s*([^，。,；;\s】\]]{2,20})"#,
            #"元\s*[（(]([^）)，。,；;]{2,20})[）)]"#,
            #"(?:财付通|微信支付|支付宝|美团|京东|拼多多)[\-—(（]([^，。,；;)）]{2,18}?)(?:快捷支付|网上支付|消费|支出|扣款|人民币|RMB|$)"#,
            #"在\s*([^，。,；;\s]{2,20}?)(?:快捷支付|网上支付|消费|支出|扣款|人民币|RMB)"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges >= 2,
               let range = Range(m.range(at: 1), in: text) {
                let candidate = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: " ：:()-（）【】"))
                if !candidate.isEmpty && !candidate.contains("人民币") && !candidate.contains("余额") {
                    return candidate
                }
            }
        }
        if text.contains("支付宝") { return "支付宝消费" }
        if text.contains("财付通") || text.contains("微信") { return "微信支付消费" }
        return bank.isEmpty ? "银行卡消费" : "\(bank)消费"
    }
}
