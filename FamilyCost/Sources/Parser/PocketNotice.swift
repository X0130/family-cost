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

    enum Kind: String, CaseIterable {
        case payment = "支付"
        case outgoing = "转出"
        case incoming = "转入"
    }

    var date: Date { Date(timeIntervalSince1970: Double(received)) }
    var kind: Kind { incoming ? .incoming : (payment == true ? .payment : .outgoing) }
    var direction: String { kind.rawValue }
    var suggestedType: TransactionType { kind == .payment ? .expense : .transfer }

    static func parse(title: String, body: String, now: Date = Date()) -> PocketNotice? {
        guard title.utf8.count < 512, body.utf8.count < 768 else { return nil }
        func fields(_ value:String,_ pattern:String) -> [String]? {
            let text = value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.contains(where:{ $0.isNewline }),
                  let regex = try? NSRegularExpression(pattern:pattern),
                  let match = regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
            return (1..<match.numberOfRanges).map { i in
                (text as NSString).substring(with:match.range(at:i)).trimmingCharacters(in:.whitespaces)
            }
        }
        guard let heading = fields(title,#"^小荷包\s*「([^「」]{1,48})」\s*资金变动$"#),
              !heading[0].isEmpty,
              let parts = fields(body,#"^([^,。<>¥]{1,48}?)\s*(转出了?|转入了?|支付了)\s*¥?\s*((?:[0-9]{1,10}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,2})?)\s*元(?:\s*,?\s*点击查看详情\s*[>›》]?)?[。.]?$"#),
              !parts[0].isEmpty,
              !["转出","转入","支付","验证码","动态码","失败","撤销","待确认","退款","取消","待付款","未完成","余额不足","正在","即将"].contains(where:{ parts[0].contains($0) }),
              !["未","待","请","将","需","拟","未成功"].contains(where:{ parts[0].hasSuffix($0) })
        else { return nil }
        let amount = parts[2].replacingOccurrences(of:",",with:"").split(separator:".")
        guard let whole = Int(amount[0]), whole < 10_000_000_000 else { return nil }
        let fraction = amount.count == 1 ? 0 : Int((String(amount[1]) + "0").prefix(2)) ?? 0
        let cents = whole * 100 + fraction
        guard cents > 0 else { return nil }
        return PocketNotice(id:UUID().uuidString,pocket:heading[0],member:parts[0],cents:cents,
                            incoming:parts[1].hasPrefix("转入"),received:Int64(now.timeIntervalSince1970),
                            payment:parts[1] == "支付了" ? true : nil)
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
            let key = PocketSignal(note).group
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
    static let prefix = "fcpending_"
    static let billPrefix = "fcposted_"

    static func message(_ id:String, notice:PocketNotice? = nil) -> TransactionRecord {
        TransactionRecord(id:prefix + id,ledgerId:notice?.kind == .payment ? paymentLedger : ledger,
            accountId:nil,targetAccountId:nil,
            type:notice?.incoming == true ? .income : .expense,amountCents:notice?.cents ?? 0,
            categoryId:"",merchant:notice?.pocket ?? "",note:"",occurredAt:notice?.received ?? 0,
            paidByMemberId:"",paidByName:notice?.member ?? "",paymentLabel:"",fingerprint:"",
            isDeleted:true,updatedAt:notice == nil ? 2 : 1)
    }

    static func identifier(_ row:TransactionRecord) -> String? {
        guard row.ledgerId == ledger ||
                (row.ledgerId == paymentLedger && row.type == .expense && row.updatedAt == 1),
              row.id.hasPrefix(prefix), row.isDeleted else { return nil }
        let id = String(row.id.dropFirst(prefix.count))
        return UUID(uuidString:id) == nil ? nil : id
    }

    static func pending(_ row:TransactionRecord) -> PocketNotice? {
        guard let id = identifier(row), row.updatedAt == 1, row.occurredAt > 0,
              row.type == .expense || row.type == .income, (1..<1_000_000_000_000).contains(row.amountCents),
              (1...48).contains(row.merchant.count), (1...48).contains(row.paidByName.count) else { return nil }
        return PocketNotice(id:id,pocket:row.merchant,member:row.paidByName,cents:row.amountCents,
                            incoming:row.type == .income,received:row.occurredAt,
                            payment:row.ledgerId == paymentLedger ? true : nil)
    }
}

extension Notification.Name {
    static let pocketInboxChanged = Notification.Name("familycost.pocketInboxChanged")
}
