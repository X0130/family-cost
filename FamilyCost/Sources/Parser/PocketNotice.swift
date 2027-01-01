import Foundation

// Notification text has no stable order number or actual payment time. This is a
// local inbox item, never a TransactionRecord or an order deduplication key.
struct PocketNotice: Identifiable, Codable, Equatable {
    let id: String
    let pocket: String
    let member: String
    let cents: Int
    let incoming: Bool
    let received: Int64

    var date: Date { Date(timeIntervalSince1970: Double(received)) }
    var direction: String { incoming ? "转入" : "转出" }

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
              let parts = fields(body,#"^([^,。<>¥]{1,48}?)\s*(转出|转入)了?\s*¥?\s*((?:[0-9]{1,10}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,2})?)\s*元(?:\s*,?\s*点击查看详情\s*[>›》]?)?[。.]?$"#),
              !parts[0].isEmpty,
              !["转出","转入","验证码","动态码","失败","撤销","待确认","退款","支付密码"].contains(where:{ parts[0].contains($0) })
        else { return nil }
        let amount = parts[2].replacingOccurrences(of:",",with:"").split(separator:".")
        guard let whole = Int(amount[0]), whole < 10_000_000_000 else { return nil }
        let fraction = amount.count == 1 ? 0 : Int((String(amount[1]) + "0").prefix(2)) ?? 0
        let cents = whole * 100 + fraction
        guard cents > 0 else { return nil }
        return PocketNotice(id:UUID().uuidString,pocket:heading[0],member:parts[0],cents:cents,
                            incoming:parts[1] == "转入",received:Int64(now.timeIntervalSince1970))
    }
}

extension Notification.Name {
    static let pocketInboxChanged = Notification.Name("familycost.pocketInboxChanged")
}
