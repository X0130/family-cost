import Foundation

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

// Use the same CNY valuation for the header and each goal, regardless of
// which ledger is currently visible or how the investment page is formatted.
struct LedgerNetAssets {
    let assets: Int
    let debt: Int
    let incomplete: Bool
    var net: Int { assets - debt }

    init(scope:ViewScope, accounts:[AccountBalanceSummary], privateData:Data,
         goals:[SavingsGoal], book:PriceBook) {
        let portfolio = PortfolioRows(scope:scope,privateData:privateData,goals:goals)
        let investments = HoldingTotals(portfolio.items.map { $0.value(book) })
        let active = accounts.filter { scope.includes($0.account.scope) && !$0.account.isDeleted }
        assets = active.reduce(investments.included) { $0 + max(0,$1.currentBalanceCents) }
        debt = active.reduce(0) { $0 + max(0,-$1.currentBalanceCents) }
        incomplete = portfolio.incomplete || investments.missing
    }
}

// Both existing stores keep their format. The local journal lets us finish the
// UserDefaults write if the app is interrupted immediately after a SQLite commit.
struct PendingHoldingMove: Codable {
    static let key = "fc_pending_position_move"
    static let localKey = "fc15_holdings"
    let before, after: Data
    let familyID: String
    let removed: Bool

    static func recover() throws {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey:key) else { return }
        let move = try JSONDecoder().decode(Self.self,from:data)
        let current = defaults.data(forKey:localKey) ?? Data()
        if current != move.after, try DatabaseManager.shared.hasPositionRecord(id:move.familyID,removed:move.removed) {
            guard current == move.before else { throw LedgerError("持仓转移时本机数据有变化，已保留当前记录") }
            defaults.set(move.after,forKey:localKey)
        }
        defaults.removeObject(forKey:key)
    }
}

@MainActor
extension AppViewModel {
    func changePosition(_ input:Holding, shared:Bool, original:Holding?, remove:Bool = false) throws {
        try applyPositions([HoldingEdit(item:input,original:original,remove:remove)],shared:shared)
    }

    func applyPositions(_ edits:[HoldingEdit],shared:Bool,expected:[Holding]? = nil) throws {
        try PendingHoldingMove.recover()
        guard !edits.isEmpty, scope.matches(family:shared) else { throw LedgerError("请核对当前账本") }
        if shared {
            try DatabaseManager.shared.changeSharedPositions(edits,expected:expected)
            reload()
            triggerRemoteSync(reason:"家庭理财持仓")
        } else {
            let defaults = UserDefaults.standard
            let key = PendingHoldingMove.localKey
            guard let items = PortfolioRows.local(defaults.data(forKey:key) ?? Data()) else {
                throw LedgerError("本机持仓读取失败，已保留原数据")
            }
            if let expected, items != expected { throw LedgerError("本机持仓已更新，请重新识别后核对") }
            let next = try HoldingEdit.apply(edits,to:items)
            defaults.set(try JSONEncoder().encode(next),forKey:key)
        }
        WidgetSnapshot.refresh(scope:scope)
    }

    func movePosition(_ input:Holding,from source:LedgerHolding) throws -> LedgerHolding {
        let defaults = UserDefaults.standard
        guard scope.matches(family:source.shared), !defaults.bool(forKey:"fc15_localOnly") else {
            throw LedgerError("请确认当前账本和家庭共享设置")
        }
        try PendingHoldingMove.recover()
        let before = defaults.data(forKey:PendingHoldingMove.localKey) ?? Data()
        guard let items = PortfolioRows.local(before) else { throw LedgerError("本机持仓读取失败，已保留原数据") }
        let (local,family) = try HoldingEdit.move(input,from:source)
        let after = try JSONEncoder().encode(HoldingEdit.apply([local],to:items))
        let familyRow = LedgerHolding(item:family.item,shared:true)
        let pending = PendingHoldingMove(before:before,after:after,familyID:familyRow.id,removed:family.remove)
        defaults.set(try JSONEncoder().encode(pending),forKey:PendingHoldingMove.key)
        do { try DatabaseManager.shared.changeSharedPositions([family]) }
        catch {
            defaults.removeObject(forKey:PendingHoldingMove.key)
            throw error
        }
        defaults.set(after,forKey:PendingHoldingMove.localKey)
        defaults.removeObject(forKey:PendingHoldingMove.key)
        reload()
        WidgetSnapshot.refresh(scope:scope)
        triggerRemoteSync(reason:"持仓切换账本")
        return source.shared ? LedgerHolding(item:local.item,shared:false) : familyRow
    }
}
