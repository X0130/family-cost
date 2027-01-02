import Foundation

// Notification text has no stable order number or actual payment time. This is a
// family inbox item. It has no effect on balances before explicit confirmation.
struct PocketNotice: Identifiable, Codable, Equatable {
    let id: String
    let pocket: String
    let member: String
    let cents: Int
    let incoming: Bool
    let received: Int64
    // An older outgoing notice only said 转出. Never infer a purchase from it.
    var payment: Bool? = nil
    // A receipt awaiting a payer retains only the structured fields. Stable
    // order identity is shared with screenshots and CSV, never the raw number.
    var receiptOrder: String? = nil
    var receiptPrior: String? = nil
    var receiptPurpose: String? = nil

    static func saveResult(syncFailed:Bool) -> String {
        syncFailed ? "已加入待核对，当时未能同步到家庭" : "已加入待核对"
    }

    static func receiptID(_ key: String) -> String? {
        guard key.range(of: #"^order:[0-9a-f]{64}$"#, options: .regularExpression) != nil else { return nil }
        let hex = String(key.dropFirst(6).prefix(32))
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32]
        let value = groups.map { String(hex.dropFirst($0.lowerBound).prefix($0.count)) }.joined(separator: "-")
        return UUID(uuidString: value)?.uuidString
    }

    static func receipt(_ bill: ParsedBill, pocket: String) -> PocketNotice? {
        guard bill.channel == .alipay, bill.type == .expense, !bill.payerLabel.isEmpty,
              let id = receiptID(bill.orderKey), receiptID(bill.priorTransfer) != nil,
              let when = bill.created, !bill.ambiguousPaymentTime else { return nil }
        // Do not forward parenthesized legal names from screenshot headers.
        let nickname = String(bill.payerLabel.prefix(while: { $0 != "(" && $0 != "（" }))
        let label = PaymentOrder.aliases(nickname).isEmpty ? PaymentOrder.unknownPayer : nickname
        let accountName = (1...48).contains(pocket.count) ? pocket : "日常消费"
        return PocketNotice(id:id, pocket:accountName, member:label, cents:bill.amountCents,
                            incoming:false, received:Int64(when.timeIntervalSince1970), payment:true,
                            receiptOrder:bill.orderKey, receiptPrior:bill.priorTransfer, receiptPurpose:bill.merchant)
    }

    enum Kind: String, CaseIterable {
        case payment = "支付"
        case outgoing = "转出"
        case incoming = "转入"
    }

    var date: Date { Date(timeIntervalSince1970: Double(received)) }
    var kind: Kind { incoming ? .incoming : (payment == true ? .payment : .outgoing) }
    var direction: String { kind.rawValue }
    var suggestedType: TransactionType { kind == .payment ? .expense : .transfer }

    // Keep a local recovery hint even if a later automation succeeds. Never
    // persist the unmatched title, amount, member or body.
    static let missedKey = "fc_pocket_last_missed_at"

    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(title: String, body: String, now: Date = Date()) -> PocketNotice? {
        guard title.utf8.count < 512, body.utf8.count < 768 else { return nil }
        func fields(_ value:String,_ pattern:String) -> [String]? {
            let text = normalized(value)
            guard let regex = try? NSRegularExpression(pattern:pattern),
                  let match = regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
            return (1..<match.numberOfRanges).map { i in
                (text as NSString).substring(with:match.range(at:i)).trimmingCharacters(in:.whitespaces)
            }
        }
        let normalizedTitle = normalized(title)
            .replacingOccurrences(of: "【", with: "「").replacingOccurrences(of: "】", with: "」")
            .replacingOccurrences(of: "“", with: "「").replacingOccurrences(of: "”", with: "」")
        guard let heading = fields(normalizedTitle,#"^小荷包\s*「([^「」]{1,48})」\s*资金变动$"#),
              !heading[0].isEmpty, !heading[0].contains(where: { $0.isNewline }),
              let parts = fields(body,#"^([^,。<>¥\r\n]{1,48}?)\s*(转出了?|转入了?|支付了|付款了|消费了)\s*¥?\s*((?:[0-9]{1,10}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,2})?)\s*元(?:\s*[,。.]?\s*点击查看详情\s*[>›》]{0,2})?[。.]?$"#),
              !parts[0].isEmpty, !parts[0].contains(where: { $0.isNewline }),
              !["转出","转入","支付","付款","消费","验证码","动态码","失败","撤销","待确认","退款","取消","待付款","未完成","余额不足","正在","即将"].contains(where:{ parts[0].contains($0) }),
              !["未","待","请","将","需","拟","未成功"].contains(where:{ parts[0].hasSuffix($0) })
        else { return nil }
        let amount = parts[2].replacingOccurrences(of:",",with:"").split(separator:".")
        guard let whole = Int(amount[0]), whole < 10_000_000_000 else { return nil }
        let fraction = amount.count == 1 ? 0 : Int((String(amount[1]) + "0").prefix(2)) ?? 0
        let cents = whole * 100 + fraction
        guard cents > 0 else { return nil }
        return PocketNotice(id:UUID().uuidString,pocket:heading[0],member:parts[0],cents:cents,
                            incoming:parts[1].hasPrefix("转入"),received:Int64(now.timeIntervalSince1970),
                            payment:parts[1].hasPrefix("转") ? nil : true)
    }
}

// Two devices can receive independent pushes without an order number. Keep
// their original receive times, even if the bill's transaction time is edited.
// A match is only a review candidate. The user can retain both purchases.
struct PocketSignal {
    private static let prefix = "pocket-notice:"
    let group:String
    let time:Int64

    init(_ notice:PocketNotice) {
        group = PocketStatement.digest("\(notice.pocket.utf8.count):\(notice.pocket)\(notice.member):\(notice.direction):\(notice.cents)")
        time = notice.received
    }

    init?(_ bill:TransactionRecord) {
        guard bill.id.hasPrefix(PocketWire.billPrefix), bill.fingerprint.hasPrefix(Self.prefix) else { return nil }
        let values = bill.fingerprint.dropFirst(Self.prefix.count).split(separator:":")
        guard values.count == 2, values[0].count == 64, let received = Int64(values[1]), received > 0 else { return nil }
        group = String(values[0])
        time = received
    }

    var fingerprint:String { Self.prefix + group + ":" + String(time) }
    var retained:String { "pocket-kept:" + group + ":" + String(time) }
    func near(_ other:Self) -> Bool { group == other.group && abs(time - other.time) <= 90 }

    func candidates(in rows:[TransactionRecord]) -> Set<String> {
        Set(rows.compactMap { row -> String? in
            guard let other = PocketSignal(row), near(other) else { return nil }
            return row.id
        })
    }
}

// Groups are a presentation of the original rows, never a replacement for
// them. Pick the same representative on both phones, including timestamp ties.
struct PocketGroup: Identifiable {
    let first: PocketNotice
    var others: [PocketNotice] = []
    var id: String { first.id }
    var all: [PocketNotice] { [first] + others }
    var combined: Bool { !others.isEmpty }

    static func make(_ notices: [PocketNotice]) -> [PocketGroup] {
        var groups = [PocketGroup]()
        var latest = [String:Int]()
        for note in notices.sorted(by:{ ($0.received,$0.id) < ($1.received,$1.id) }) {
            // Same-price receipts with distinct orders must remain separate.
            let key = note.receiptOrder ?? PocketSignal(note).group
            if let i = latest[key], PocketSignal(groups[i].first).near(PocketSignal(note)) {
                groups[i].others.append(note)
            } else {
                latest[key] = groups.count
                groups.append(PocketGroup(first:note))
            }
        }
        return Array(groups.reversed())
    }
}

// The deployed family service only merges specific collections by ID. Carry
// inbox events in a separate ledger namespace in the existing wire format.
// Old apps skip this ledger. No transport row is inserted into transactions.
// A receipt at revision 2 always supersedes its draft at revision 1, even if
// an offline device later sends the old draft or its clock is ahead.
enum PocketWire {
    static let ledger = "familycost.pocket.inbox.v1"
    // v1 clients would reinterpret a payment as a transfer. Keep the same
    // event ID and v1 close message so revision 2 still wins on every client.
    private static let paymentLedger = "familycost.pocket.inbox.v2"
    // Older clients must not strip the receipt's order when confirming it.
    private static let receiptLedger = "familycost.pocket.inbox.v3"
    static let prefix = "fcpending_"
    static let billPrefix = "fcposted_"

    static func message(_ id:String, notice:PocketNotice? = nil) -> TransactionRecord {
        let target = notice?.receiptOrder != nil ? receiptLedger : (notice?.kind == .payment ? paymentLedger : ledger)
        return TransactionRecord(id:prefix + id,ledgerId:target,
            accountId:nil,targetAccountId:nil,
            type:notice?.incoming == true ? .income : .expense,amountCents:notice?.cents ?? 0,
            categoryId:"",merchant:notice?.pocket ?? "",note:notice?.receiptPurpose ?? "",occurredAt:notice?.received ?? 0,
            paidByMemberId:"",paidByName:notice?.member ?? "",paymentLabel:notice?.receiptPrior ?? "",fingerprint:notice?.receiptOrder ?? "",
            isDeleted:true,updatedAt:notice == nil ? 2 : 1)
    }

    static func identifier(_ row:TransactionRecord) -> String? {
        guard row.ledgerId == ledger ||
                ((row.ledgerId == paymentLedger || row.ledgerId == receiptLedger) && row.type == .expense && row.updatedAt == 1),
              row.id.hasPrefix(prefix), row.isDeleted else { return nil }
        let id = String(row.id.dropFirst(prefix.count))
        return UUID(uuidString:id) == nil ? nil : id
    }

    // A successful HTTP response can still be a stale snapshot. An explicit
    // close supersedes a pending event, but the reverse is never true.
    static func acknowledged(_ sent: [TransactionRecord], by returned: [TransactionRecord]) -> Bool {
        let notices = sent.filter { identifier($0) != nil }
        guard !notices.isEmpty else { return true }
        var revisions: [String:Int64] = [:]
        for row in returned {
            if let id = identifier(row), row.updatedAt == 2 || pending(row) != nil {
                revisions[id] = max(revisions[id] ?? 0, row.updatedAt)
            } else if row.ledgerId == DatabaseManager.familyLedgerID, row.id.hasPrefix(billPrefix) {
                revisions[String(row.id.dropFirst(billPrefix.count))] = 2
            }
        }
        return notices.allSatisfy { (revisions[String($0.id.dropFirst(prefix.count))] ?? 0) >= $0.updatedAt }
    }

    static func pending(_ row:TransactionRecord) -> PocketNotice? {
        guard let id = identifier(row), row.updatedAt == 1, row.occurredAt > 0,
              row.type == .expense || row.type == .income, (1..<1_000_000_000_000).contains(row.amountCents),
              (1...48).contains(row.merchant.count), (1...48).contains(row.paidByName.count) else { return nil }
        if row.ledgerId == receiptLedger {
            guard PocketNotice.receiptID(row.fingerprint) == id, PocketNotice.receiptID(row.paymentLabel) != nil,
                  (1...80).contains(row.note.count), !row.note.contains(where:{ $0.isNewline }) else { return nil }
            return PocketNotice(id:id,pocket:row.merchant,member:row.paidByName,cents:row.amountCents,
                                incoming:false,received:row.occurredAt,payment:true,
                                receiptOrder:row.fingerprint,receiptPrior:row.paymentLabel,receiptPurpose:row.note)
        }
        return PocketNotice(id:id,pocket:row.merchant,member:row.paidByName,cents:row.amountCents,
                            incoming:row.type == .income,received:row.occurredAt,
                            payment:row.ledgerId == paymentLedger ? true : nil)
    }
}

extension Notification.Name {
    static let pocketInboxChanged = Notification.Name("familycost.pocketInboxChanged")
}
