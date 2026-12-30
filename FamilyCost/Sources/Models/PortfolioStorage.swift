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
