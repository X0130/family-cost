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
    let amountCents: Int
    let merchant: String
    let paymentMethod: String
    var suggestedNote: String = ""
    var externalEventId: String? = nil
    let confidence: Double
}

enum PaymentLayoutParser {
    private static let standardAnchors = [
        "支付成功", "付款成功", "付款方式", "支付方式", "扣款方式",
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
            .map { OCRLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), box: $0.box) }
            .filter { !$0.text.isEmpty }

        guard isPaymentScreen(lines) else { return nil }

        let joined = lines.map(\.text).joined(separator: " ")
        if standardAnchors.contains(where: { joined.contains($0) }) {
            return parseStandardPayment(lines: lines, joined: joined)
        }
        return parseFallbackReceiptOrOrder(lines: lines, joined: joined)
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

    private static func parseFirstMoneyCents(in text: String) -> Int? {
        let regex = try? NSRegularExpression(pattern: #"[¥￥+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)"#)
        let ns = text as NSString
        guard let m = regex?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let numStr = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
        guard let val = Double(numStr), val > 0, val < 1_000_000 else { return nil }
        return Int((val * 100.0).rounded())
    }

    private static func extractPrimaryAmount(from lines: [OCRLine]) -> (Int, OCRLine)? {
        let regex = try? NSRegularExpression(pattern: #"[¥￥+-]?\s*(\d{1,7}(?:,\d{3})*(?:\.\d{1,2})?)"#)
        var bestCandidate: (cents: Int, score: Double, line: OCRLine)?

        for line in lines {
            if line.text.contains(":") || line.text.count > 18 { continue }
            if line.text.contains("优惠") || line.text.contains("满减") || line.text.contains("立减") { continue }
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

    private static func findAdjacentValue(forLabels labels: [String], in lines: [OCRLine]) -> String? {
        let sortedLabels = labels.sorted { $0.count > $1.count }
        for labelLine in lines {
            guard let matchedKey = sortedLabels.first(where: { labelLine.text.contains($0) }),
                  let range = labelLine.text.range(of: matchedKey) else { continue }

            let suffix = labelLine.text[range.upperBound...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:>\t"))
            if !suffix.isEmpty {
                return suffix
            }

            let sameRow = lines
                .filter { $0.box.minX > labelLine.box.maxX - 0.02 }
                .filter { abs($0.box.midY - labelLine.box.midY) < 0.04 }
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
