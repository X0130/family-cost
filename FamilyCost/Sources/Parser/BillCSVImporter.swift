import CoreFoundation
import Foundation

struct CSVImportReport {
    let sourceName: String
    let totalRows: Int
    let skippedDuplicates: Int
    let reviewCount: Int
    let importedCount: Int
}

struct ParsedCSVBillRow {
    let orderId: String?
    let occurredAt: Int64
    let merchant: String
    let goodsNote: String
    let type: TransactionType
    let amountCents: Int
    let paymentMethod: String
    let channel: PaymentChannel
}

/// Parses official WeChat Pay (UTF-8) and Alipay (GB18030/GBK or UTF-8) exported CSV bills,
/// skipping their top summary banners and deduplicating against existing local/synced transactions.
enum BillCSVImporter {
    static func decodeCSVText(from data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        let gb18030CF = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030CF)) {
            return gb
        }
        return nil
    }

    static func parseRows(from text: String) -> (sourceName: String, rows: [ParsedCSVBillRow]) {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var headerIndex: Int?
        var headerCols: [String] = []
        var isAlipay = false

        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("交易时间") && (trimmed.contains("金额") || trimmed.contains("交易对方")) {
                headerIndex = idx
                headerCols = splitCSVLine(trimmed).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if trimmed.contains("商品说明") || trimmed.contains("收/付款方式") {
                    isAlipay = true
                }
                break
            }
        }

        guard let startIdx = headerIndex else {
            return ("未知账单", [])
        }

        func colIndex(_ keys: [String]) -> Int? {
            for k in keys {
                if let i = headerCols.firstIndex(where: { $0.contains(k) }) { return i }
            }
            return nil
        }

        let timeCol = colIndex(["交易时间"]) ?? 0
        let counterpartyCol = colIndex(["交易对方", "商户"]) ?? 2
        let goodsCol = colIndex(["商品说明", "商品"]) ?? 3
        let directionCol = colIndex(["收/支", "收支"]) ?? 4
        let amountCol = colIndex(["金额(元)", "金额"]) ?? 5
        let payCol = colIndex(["收/付款方式", "支付方式", "付款方式"]) ?? 6
        let orderCol = headerCols.firstIndex { ["交易订单号","交易号","交易单号","交易流水号","订单号"].contains($0) }
        let kindCol = colIndex(["交易类型", "交易分类"])
        let statusCol = colIndex(["交易状态", "当前状态"])

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")

        let altFormatter = DateFormatter()
        altFormatter.dateFormat = "yyyy/MM/dd HH:mm"
        altFormatter.locale = Locale(identifier: "zh_CN")
        altFormatter.timeZone = formatter.timeZone

        var rows: [ParsedCSVBillRow] = []
        for idx in (startIdx + 1)..<lines.count {
            let rawLine = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if rawLine.isEmpty || rawLine.hasPrefix("---") { continue }

            let cols = splitCSVLine(rawLine).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cols.count > max(timeCol, amountCol) else { continue }

            let status = statusCol.flatMap { $0 < cols.count ? cols[$0] : nil } ?? ""
            if ["关闭","失败","处理中","待支付","已取消","退款中"].contains(where:{ status.contains($0) }) { continue }

            let timeStr = cols[timeCol]
            let parsedDate = formatter.date(from: timeStr) ?? altFormatter.date(from: timeStr)
            guard let date = parsedDate else { continue }

            let rawAmt = cols[amountCol]
                .replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: "￥", with: "")
                .replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let amountCents = MoneyFormat.parse(rawAmt), amountCents > 0 else { continue }
            

            let merchant = counterpartyCol < cols.count && !cols[counterpartyCol].isEmpty
                ? cols[counterpartyCol]
                : (isAlipay ? "支付宝消费" : "微信支付消费")
            let goods = goodsCol < cols.count ? cols[goodsCol] : ""
            let dir = directionCol < cols.count ? cols[directionCol] : "支出"
            let pay = payCol < cols.count ? cols[payCol] : ""

            let txType: TransactionType
            let kind = kindCol.flatMap { $0 < cols.count ? cols[$0] : nil } ?? ""
            let refund = kind.contains("退款") || goods.contains("退款") || dir.contains("退款") || status.contains("退款")
            // A partial-refund status annotates the debit. Only the separate credit reverses spending.
            if dir == "支出" && !kind.hasPrefix("退款") && (status.contains("退款") || goods.contains("部分退款")) {
                txType = .expense
            } else if refund {
                guard !dir.contains("支出"), !BankTextParser.refundPendingOrFailed(status + kind + goods),
                      ["退款成功","已退款","退款已到账","退款已入账","交易成功","已完成","已收款"].contains(status) else { continue }
                txType = .refund
            } else if goods.contains("信用卡还款") || kind.contains("还款") || kind.contains("提现") {
                txType = .transfer
            } else if dir.contains("收入") {
                txType = .income
            } else if dir.contains("不计收支") || dir == "/" || merchant.contains("余额宝") || merchant.contains("零钱通") || goods.contains("还款") {
                txType = .transfer
            } else {
                txType = .expense
            }

            let order = orderCol.flatMap { $0 < cols.count ? cols[$0] : nil }
            rows.append(ParsedCSVBillRow(
                orderId: order.flatMap { $0.count >= 8 && !$0.contains("*") && !$0.contains("E+") ? $0 : nil },
                occurredAt: Int64(date.timeIntervalSince1970),
                merchant: merchant,
                goodsNote: (goods == "/" || goods == merchant) ? "" : goods,
                type: txType,
                amountCents: amountCents,
                paymentMethod: (pay == "/" ? "" : pay),
                channel: isAlipay ? .alipay : .wechatPay
            ))
        }

        return (isAlipay ? "支付宝账单" : "微信账单", rows)
    }

    static func splitCSVLine(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current)
        return result
    }

    static func importAndReconcile(data: Data) throws -> CSVImportReport {
        guard let text = decodeCSVText(from: data) else {
            throw NSError(domain: "FamilyCost.CSV", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法解码该 CSV 文件（支持微信 UTF-8 与支付宝 GB18030/GBK）"
            ])
        }

        let (sourceName, rows) = parseRows(from: text)
        let db = DatabaseManager.shared
        guard !rows.isEmpty else { throw LedgerError("没有解析到有效交易，请检查平台、表头和日期格式") }
        var records = [TransactionRecord]()
        var legacy = [String:String]()
        for row in rows {
            let parsed = ParsedBill(
                channel: row.channel,
                type: row.type,
                amountCents: row.amountCents,
                merchant: row.merchant,
                paymentMethod: row.paymentMethod,
                suggestedNote: row.goodsNote,
                confidence: 0.92
            )
            let resolved = try BillResolver.resolve(parsed, now: Date(timeIntervalSince1970: TimeInterval(row.occurredAt)))
            var tx = resolved.record
            if let order = row.orderId {
                let key = PaymentOrder.key(order,type:row.type,channel:row.channel)
                if !key.isEmpty {
                    tx.fingerprint = key
                    if row.channel == .alipay && (row.type == .expense || row.type == .transfer) {
                        legacy[key] = PaymentOrder.priorTransferKey(order)
                    }
                }
            }
            records.append(tx)
        }
        let (skipped, review) = try db.insertBatch(records,legacy:legacy)

        return CSVImportReport(
            sourceName: sourceName,
            totalRows: rows.count,
            skippedDuplicates: skipped,
            reviewCount: review, importedCount: records.count - skipped
        )
    }
}
