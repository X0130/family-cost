import Foundation

enum InvestmentKind: String, Codable, CaseIterable {
    case gold = "XAU", bitcoin = "BTC", other = "manual"
    var label: String {
        switch self { case .gold: return "黄金"; case .bitcoin: return "BTC"; case .other: return "其他" }
    }
    var unit: String {
        switch self { case .gold: return "克"; case .bitcoin: return "枚"; case .other: return "份" }
    }
}

struct PositionChange: Codable, Equatable {
    let time: Int64
    let before, after: String
    let kind: InvestmentKind
}

struct Holding: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: InvestmentKind = .gold
    var name = ""
    var units = ""
    var basis = ""
    var manual = ""
    var movements: [PositionChange]?
    func value(_ prices: PriceBook) -> Int? {
        guard let quantity = MarketMath.number(units), let price = kind == .other ? MarketMath.number(manual) : prices.price(kind) else { return nil }
        return MarketMath.cents(quantity * price)
    }
    var cost: Int? { MoneyFormat.parse(basis.replacingOccurrences(of:",",with:".")) }
    var title: String { name.isEmpty ? kind.label : name }
    var valid: Bool {
        guard MarketMath.number(units) != nil, name.count <= 30 else { return false }
        if kind != .other { return basis.isEmpty || cost != nil }
        guard cost != nil else { return false }
        return !name.isEmpty && value(PriceBook()) != nil
    }
}

struct MarketTick: Codable {
    let symbol: String
    let currency: String
    let price: Decimal
    let updatedAt: Date
    func valid(for kind: InvestmentKind, now: Date) -> Bool {
        symbol == kind.rawValue && currency == "USD" && price > 0 && price < 1_000_000_000 &&
        updatedAt.timeIntervalSince(now) <= 60 && updatedAt.timeIntervalSince1970 > 0
    }
}

struct ReferenceFX: Codable {
    let date: String
    let base: String
    let quote: String
    let rate: Decimal
    var day: Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier:"en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT:0)
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from:date)
    }
    var valid: Bool {
        base == "USD" && quote == "CNY" && rate > 0 && rate < 100 && (day ?? .distantFuture) <= Date().addingTimeInterval(86400)
    }
}

struct PriceBook: Codable {
    var ticks = [String:MarketTick]()
    var fx: ReferenceFX?
    func price(_ kind: InvestmentKind) -> Decimal? {
        guard let tick = ticks[kind.rawValue], tick.valid(for:kind,now:Date()), let fx, fx.valid else { return nil }
        return MarketMath.convert(usd:tick.price,rate:fx.rate,gold:kind == .gold)
    }
    func total(_ items: [Holding]) -> Int? {
        guard !items.isEmpty else { return nil }
        var total = 0
        for item in items {
            guard let cents = item.value(self), cents <= Int.max - total else { return nil }
            total += cents
        }
        return total
    }
    static func fetch<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string:path) else { throw URLError(.badURL) }
        let request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:10)
        let (data,response) = try await URLSession.shared.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 16384 else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type,from:data)
    }
}

struct LedgerHolding: Identifiable {
    let item: Holding
    let shared: Bool
    var id: String { (shared ? "holding_" : "local_") + item.id.uuidString }
    var markKey: String { id + "_" + item.kind.rawValue }
}

// Shared positions use the existing family asset collection. Its opaque JSON field
// holds a versioned position instead of a deposit list for IDs in this namespace.
extension SavingsGoal {
    private struct PositionPayload: Codable {
        let version: Int
        let position: Holding
    }
    var isPosition: Bool { id.hasPrefix("holding_") }
    var sharedPosition: LedgerHolding? {
        guard isPosition, !isDeleted, let depositsJSON, depositsJSON.utf8.count <= 4096,
              let value = try? JSONDecoder().decode(PositionPayload.self,from:Data(depositsJSON.utf8)),
              value.version == 1, value.position.valid else { return nil }
        let row = LedgerHolding(item:value.position,shared:true)
        return row.id == id ? row : nil
    }
    static func positionRow(_ item: Holding, removed: Bool, revision: Int64) throws -> SavingsGoal {
        let json = try JSONEncoder().encode(PositionPayload(version:1,position:item))
        guard removed || json.count <= 4096 else { throw LedgerError("这笔持仓内容过长，请精简后再保存") }
        return SavingsGoal(id:LedgerHolding(item:item,shared:true).id,name:"家庭理财 · 请使用新版查看",
                           targetCents:0,currentCents:0,deadlineText:"",
                           depositsJSON:removed ? nil : String(decoding:json,as:UTF8.self),
                           isDeleted:removed,updatedAt:revision)
    }
}

struct PortfolioRows {
    let rows: [LedgerHolding]
    let incomplete: Bool
    var items: [Holding] { rows.map(\.item) }

    static func local(_ data:Data) -> [Holding]? {
        guard !data.isEmpty else { return [] }
        guard let items = try? JSONDecoder().decode([Holding].self,from:data),
              Set(items.map(\.id)).count == items.count else { return nil }
        return items
    }
    init(scope:ViewScope, privateData:Data, goals:[SavingsGoal]) {
        let shared = scope == .personal ? [] : goals.filter { $0.isPosition && !$0.isDeleted }
        let family = shared.compactMap(\.sharedPosition)
        let personal: [Holding]? = scope == .family ? [] : Self.local(privateData)
        rows = family + (personal ?? []).map { LedgerHolding(item:$0,shared:false) }
        incomplete = family.count != shared.count || personal == nil
    }
}

@MainActor
extension AppViewModel {
    func changePosition(_ input:Holding, shared:Bool, original:Holding?, remove:Bool = false) throws {
        var item = input
        if !remove, original?.units != item.units || original?.kind != item.kind {
            let previous = original?.kind == item.kind ? original?.units ?? "" : ""
            let event = PositionChange(time:Int64(Date().timeIntervalSince1970),before:previous,after:item.units,kind:item.kind)
            item.movements = Array(([event] + (original?.movements ?? [])).prefix(24))
        }
        guard scope.matches(family:shared), item.valid else { throw LedgerError("请核对账本、数量和总成本") }
        if shared {
            try DatabaseManager.shared.changeSharedPosition(item,original:original,remove:remove)
            reload()
            triggerRemoteSync(reason:"家庭理财持仓")
        } else {
            let key = "fc15_holdings"
            guard var items = PortfolioRows.local(UserDefaults.standard.data(forKey:key) ?? Data()) else {
                throw LedgerError("本机持仓读取失败，已保留原数据")
            }
            let index = items.firstIndex { $0.id == item.id }
            guard index.map({ items[$0] }) == original, !remove || index != nil else {
                throw LedgerError("持仓已更新，请重新打开")
            }
            if let index {
                if remove { items.remove(at:index) } else { items[index] = item }
            } else { items.append(item) }
            UserDefaults.standard.set(try JSONEncoder().encode(items),forKey:key)
        }
    }
}
