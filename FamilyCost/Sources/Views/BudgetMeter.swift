import SwiftUI

struct BudgetMeter: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    let limit: Int
    let spent: Int
    let month: Date
    let hidden: Bool

    var body: some View {
        let left = limit - spent
        let cal = Calendar.current
        let remaining = (cal.range(of:.day,in:.month,for:month)?.count ?? 1) - cal.component(.day,from:Date()) + 1
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        let ratio = max(0,Double(spent)/Double(max(limit,1)))
        VStack(alignment:.leading,spacing:8) {
            layout {
                Text(left < 0 ? "超出预算" : "预算剩余")
                if !stacked { Spacer(minLength:0) }
                PeekMoney(cents:abs(left),hidden:hidden).fontWeight(.medium).foregroundStyle(left < 0 ? Color.orange : .primary)
            }.font(.body.monospacedDigit())
            if !hidden {
                ProgressView(value:min(1,ratio))
                    .tint(left < 0 ? Color.orange : accent)
                    .accessibilityHidden(true)
                layout {
                    Text("已用 " + ratio.formatted(.percent.precision(.fractionLength(0))))
                    if left >= 0 && cal.isDate(month,equalTo:Date(),toGranularity:.month) {
                        if !stacked { Spacer(minLength:0) }
                        Text("每天可用 " + MoneyFormat.ledgerAmount(left/max(1,remaining)))
                    }
                }.font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.padding(.vertical,4)
    }
}

struct MonthlyComparison: View {
    let scope: ViewScope
    let month: Date
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var lines: [String] = []
    @State private var totals: [TransactionRecord] = []
    var body: some View {
        Section("支出变化") {
            if hidden { Label("显示金额后查看",systemImage:"eye.slash") }
            else {
                ForEach(lines.indices,id:\.self) { i in
                    Text(lines[i]).font(i == 0 ? .headline : .subheadline)
                }
                if !totals.isEmpty { NavigationLink("查看增长最多的分类") { BillList(title:"本期流水",records:totals) } }
            }
        }
        .task(id:"\(scope.rawValue)-\(month)-\(model.dataRevision)-\(hidden)") {
            lines = []
            totals = []
            guard !hidden else { return }
            do {
                let date = month, book = scope
                let report = try await Task.detached { try Self.report(book,date) }.value
                if !Task.isCancelled { lines = report.0; totals = report.1 }
            } catch { if !Task.isCancelled { lines = ["暂时无法读取历史记录"] } }
        }
    }
    nonisolated private static func report(_ book:ViewScope,_ date:Date) throws -> ([String],[TransactionRecord]) {
        let cal = Calendar.current
        let today = Date()
        let current = cal.isDate(date,equalTo:today,toGranularity:.month)
        let days = cal.component(.day,from:today)
        var periods = [[TransactionRecord]]()
        var budgets = [Int]()
        func cost(_ list:[TransactionRecord]) -> Int { list.reduce(0) { $0 + $1.netCost } }
        for n in 0...3 {
            guard let when = cal.date(byAdding:.month,value:-n,to:date) else { return ([],[]) }
            let rows = try DatabaseManager.shared.fetchTransactions(scope:book,month:when)
            if n > 0 && !rows.isEmpty { budgets.append(cost(rows)) }
            periods.append(current ? rows.filter { cal.component(.day,from:$0.occurredDate) <= days } : rows)
        }
        let now = periods[0], prev = periods[1]
        guard !now.isEmpty else { return (["本期暂无流水"],[]) }
        let delta = cost(now) - cost(prev)
        var result = [String]()
        var detail = [TransactionRecord]()
        let label = current ? "较上月同期" : "较上月"
        if prev.isEmpty { result.append("上月缺少可比记录") }
        else {
            result.append(label + (delta == 0 ? "持平" : (delta > 0 ? "多花 " : "少花 ") + MoneyFormat.yuan(fromCents:abs(delta))))
            let groups = periods.map { Dictionary(grouping:$0,by:\.costCategory).mapValues(cost) }
            let keys = Set(groups[0].keys).union(groups[1].keys)
            let changes = keys.map { ($0,groups[0][$0,default:0] - groups[1][$0,default:0]) }
            for (key,value) in changes.sorted(by:{ $0.1 > $1.1 }).filter({ $0.1 > 0 }).prefix(3) {
                if detail.isEmpty { detail = now.filter { $0.costCategory == key && $0.netCost != 0 } }
                let base = groups.dropFirst().map { $0[key,default:0] }
                let avg = base.reduce(0,+)/3
                let high = base.allSatisfy { $0 > 0 } && groups[0][key,default:0] > avg + max(5000,avg/2)
                result.append(BillCategory.find(key).name + " 增加 " + MoneyFormat.yuan(fromCents:value) + (high ? " · 高于前三月同期均值 50% 以上" : ""))
            }
            if let drop = changes.min(by:{ $0.1 < $1.1 }),drop.1 < 0 {
                result.append(BillCategory.find(drop.0).name + " 减少 " + MoneyFormat.yuan(fromCents:-drop.1))
            }
        }
        if budgets.count == 3 && budgets.allSatisfy({ $0 > 0 }) {
            result.append("下月预算参考 " + MoneyFormat.yuan(fromCents:budgets.sorted()[1]) + " · 前三个月净支出中位数")
        }
        return (result,detail)
    }
}
