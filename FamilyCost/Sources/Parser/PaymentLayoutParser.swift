import CoreGraphics
import Foundation

struct OCRLine {
    let text: String
    let box: CGRect // Vision normalized coordinates (origin at bottom-left, 0...1)
}

enum PaymentChannel: String {
    case wechatPay = "微信支付"
    case alipay = "支付宝"
    case bankBill = "银行账单"
    case unknown = "其他"
}

struct ParsedBill {
    let channel: PaymentChannel
    let type: TransactionType
    let amountCents: Int
    let merchant: String
    let paymentMethod: String
    let confidence: Double
}

enum PaymentLayoutParser {
    private static let screenAnchors = [
        "支付成功", "付款成功", "付款方式", "支付方式", "扣款方式",
        "账单详情", "交易单号", "商户单号", "收款方", "订单金额", "实付金额"
    ]

    private static let transferKeywords = [
        "提现", "零钱通转入", "余额宝转入", "余额宝转出", "信用卡还款", "花呗还款", "转入小荷包", "转账到银行卡"
    ]

    private static let refundKeywords = ["退款", "已退回", "退货"]

    /// Quick check to drop accidental back-tap screenshots (chat, video, browser).
    static func isPaymentScreen(_ lines: [OCRLine]) -> Bool {
        let joined = lines.map(\.text).joined(separator: " ")
        return screenAnchors.contains { joined.contains($0) }
    }

    /// Parses WeChat Pay and Alipay payment result / bill detail screens using Vision coordinates.
    static func parse(_ rawLines: [OCRLine]) -> ParsedBill? {
        let lines = rawLines
            .map { OCRLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), box: $0.box) }
            .filter { !$0.text.isEmpty }

        guard isPaymentScreen(lines) else { return nil }

        let joined = lines.map(\.text).joined(separator: " ")
        let channel = detectChannel(joined: joined)
        let txType = detectTransactionType(joined: joined)

        guard let (amountCents, amountLine) = extractPrimaryAmount(from: lines) else {
            return nil
        }

        let merchant = extractMerchant(from: lines, amountLine: amountLine, channel: channel)
        let paymentMethod = extractPaymentMethod(from: lines)

        var confidence = 0.65
        if !merchant.isEmpty && merchant != "未知商户" { confidence += 0.2 }
        if !paymentMethod.isEmpty { confidence += 0.15 }

        return ParsedBill(
            channel: channel,
            type: txType,
            amountCents: amountCents,
            merchant: merchant.isEmpty ? "未知商户" : merchant,
            paymentMethod: paymentMethod,
            confidence: min(confidence, 1.0)
        )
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
        if refundKeywords.contains(where: { joined.contains($0) }) {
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

    /// On both WeChat and Alipay result screens, the main transaction amount has the largest boundingBox height
    /// and sits in the upper-middle vertical band (y between 0.42 and 0.90 in Vision coordinates).
    private static func extractPrimaryAmount(from lines: [OCRLine]) -> (Int, OCRLine)? {
        let regex = try? NSRegularExpression(pattern: #"[¥￥+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)"#)
        var bestCandidate: (cents: Int, score: Double, line: OCRLine)?

        for line in lines {
            // Skip phone numbers, order IDs, timestamps
            if line.text.contains(":") || line.text.count > 18 { continue }
            let ns = line.text as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = regex?.firstMatch(in: line.text, range: range),
                  match.numberOfRanges >= 2 else { continue }

            let numStr = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
            guard let value = Double(numStr), value > 0, value < 1_000_000 else { continue }
            let cents = Int((value * 100.0).rounded())

            var score = Double(line.box.height) * 100.0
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
        let labelKeys = ["收款方", "商家", "商户全称", "商品说明", "交易对方"]
        if let value = findAdjacentValue(forLabels: labelKeys, in: lines) {
            return cleanMerchant(value)
        }

        // Fallback: on payment success pages, merchant name sits directly above the big amount line.
        let candidatesAbove = lines
            .filter { $0.box.midY > amountLine.box.maxY && $0.box.midY < amountLine.box.maxY + 0.14 }
            .filter { line in
                let t = line.text
                return !t.contains("支付成功") && !t.contains("付款成功") && !t.contains("完成") && t.count >= 2
            }
            .sorted { $0.box.midY < $1.box.midY }

        if let nearest = candidatesAbove.first {
            return cleanMerchant(nearest.text)
        }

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

    /// Finds the right-hand column text aligned on the same horizontal row as a label.
    private static func findAdjacentValue(forLabels labels: [String], in lines: [OCRLine]) -> String? {
        for labelLine in lines {
            guard labels.contains(where: { labelLine.text.contains($0) }) else { continue }

            // Case 1: "付款方式：支付宝小荷包" in the same OCR line
            for key in labels {
                if let range = labelLine.text.range(of: key) {
                    let suffix = labelLine.text[range.upperBound...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ：:>\t"))
                    if !suffix.isEmpty {
                        return suffix
                    }
                }
            }

            // Case 2: Two-column layout where value is on the right at the same Y band
            let sameRow = lines
                .filter { $0.box.minX > labelLine.box.maxX - 0.02 }
                .filter { abs($0.box.midY - labelLine.box.midY) < 0.032 }
                .sorted { $0.box.minX < $1.box.minX }

            if let rightValue = sameRow.first {
                return rightValue.text.trimmingCharacters(in: CharacterSet(charactersIn: " >"))
            }
        }
        return nil
    }

    private static func cleanMerchant(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "付款给", with: "")
            .replacingOccurrences(of: "收款方", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ：:>-"))
    }
}
