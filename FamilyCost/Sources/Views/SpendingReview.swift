import SwiftUI

struct SharedHistory: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var selection: String?
    @State private var points: [MonthlyValue] = []
    var body: some View {
        DisclosureGroup("家庭净资产趋势") {
            MonthlyChart(values: points, selection: $selection)
            Text("按共享账户当前余额和家庭流水估算。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: model.dataRevision) {
            let ids = Set(model.sharedAccounts.map(\.id))
            let now = Date()
            let c = Calendar.current
            guard let start = c.dateInterval(of: .month, for: now)?.start,
                  let first = c.date(byAdding: .month, value: -5, to: start) else { return }
            do {
                let changes = try await Task.detached {
                    let rows = try DatabaseManager.shared.fetchTransactions(scope: .family, interval: DateInterval(start: first, end: now.addingTimeInterval(1)))
                    return MonthlyValue.series(ending: now, rows: rows) { t in
                        let incoming = t.type == .transfer && ids.contains(t.targetAccountId ?? "") ? t.amountCents : 0
                        guard ids.contains(t.accountId ?? "") else { return incoming }
                        return incoming + (t.type == .expense || t.type == .transfer ? -t.amountCents - t.feeCents : t.amountCents)
                    }
                }.value
                guard !Task.isCancelled else { return }
                var balance = model.sharedTotalCents
                let reverse = changes.reversed().map { point in
                    defer { balance -= point.cents }
                    return MonthlyValue(date: point.date, cents: balance)
                }
                points = Array(reverse.reversed())
            } catch { model.problem = error.localizedDescription }
        }
    }
}

struct SpendingReview: View {
    let anchor: Date
    let scope: ViewScope
    let rows: [TransactionRecord]
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_personal_limit") private var limit = 0
    @State private var history: [[TransactionRecord]] = []
    @State private var applying = false
    @State private var applied = false
    @State private var target = ""
    @AppStorage("fc_alert_amount") private var threshold = 1000
    private let c = Calendar.current
    private func net(_ entries: [TransactionRecord]) -> Int { entries.reduce(0) { $0 + $1.netCost } }
    private func money(_ n: Int) -> String { MoneyFormat.yuan(fromCents: n) }
    private var suggestion: Int? { ScheduleMath.budget(history.map(net)) }

    var body: some View {
        Section("支出变化与预算") {
            if history.count == 3 {
                changes
                if scope == .all {
                    Text("切换到家庭或个人账本，可分别计算和设置预算。").font(.footnote)
                } else if let amount = suggestion {
                    LabeledContent("前三个月月均净支出", value: money(history.map(net).reduce(0,+)/3))
                    ReviewAction(title: "千问预算建议", purpose: "plan", amounts: Dictionary(grouping: history.flatMap { $0 }, by: \.costCategory).mapValues(net))
                    TextField("每月希望额外节省（选填）", text: $target).keyboardType(.decimalPad)
                    let saving = target.isEmpty ? 0 : (MoneyFormat.parse(target) ?? -1)
                    if saving >= 0 && saving < amount {
                        let proposed = amount - saving
                        Button("采用\(scope == .family ? "家庭" : "个人")月预算 " + money(proposed)) { applying = true }
                            .confirmationDialog("按前三个月月均支出向上取整到十元，再减去计划节省额。将替换当前月预算。", isPresented: $applying, titleVisibility: .visible) {
                                Button(scope == .family ? "更新家庭共享预算" : "更新本机个人预算") {
                                    if scope == .family { model.updateFamilyBudget(yuan: Double(proposed)/100) }
                                    else { limit = proposed }
                                    applied = model.problem == nil
                                }
                            }
                        if applied { Label("预算已更新", systemImage: "checkmark.circle") }
                    } else { Text("请填写低于建议预算的有效金额") }
                } else {
                    Text("连续三个月净支出为正后，可估算月预算。").font(.footnote).foregroundStyle(.secondary)
                }
                if scope != .personal {
                    let large = rows.filter { $0.isFamilyBill && $0.type == .expense && $0.amountCents >= threshold * 100 }
                    if !large.isEmpty {
                        NavigationLink { BillList(title: "家庭大额支出", records: large) } label: {
                            Label("家庭有 \(large.count) 笔大额支出", systemImage: "bell.badge")
                        }
                    }
                }
            } else { ProgressView() }
        }
            .task(id: "\(anchor.timeIntervalSince1970)-\(scope.rawValue)-\(model.dataRevision)") {
                history = []
                guard let start = c.dateInterval(of: .month, for: anchor)?.start else { return }
                let dates = (1...3).compactMap { c.date(byAdding: .month, value: -$0, to: start) }
                let ledger = scope
                do {
                    let result = try await Task.detached {
                        try dates.map { try DatabaseManager.shared.fetchTransactions(scope: ledger, month: $0) }
                    }.value
                    if !Task.isCancelled { history = result }
                } catch { if !Task.isCancelled { model.problem = error.localizedDescription } }
            }
    }
    private var changes: some View {
        let isNow = c.isDate(anchor, equalTo: Date(), toGranularity: .month)
        let day = c.component(.day, from: Date())
        let samples = history.map { group in group.filter { !isNow || c.component(.day, from: $0.occurredDate) <= day } }
        let current = Dictionary(grouping: rows, by: \.costCategory).mapValues(net)
        let prior = samples.map { Dictionary(grouping: $0, by: \.costCategory).mapValues(net) }
        let deltas = current.map { ($0.key, $0.value - (prior.first?[$0.key] ?? 0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        return Group {
            if let last = samples.first, !last.isEmpty, !deltas.isEmpty {
                ReviewAction(title: "请千问分析增支", purpose: "change", amounts: Dictionary(uniqueKeysWithValues: deltas))
                Text(isNow ? "较上月同期增加" : "较上月增加").font(.subheadline.weight(.medium))
                ForEach(Array(deltas.prefix(3)), id: \.0) { entry in
                    NavigationLink(value: BillBreakdown.category(entry.0)) {
                        LabeledContent(BillCategory.find(entry.0).name, value: "+" + money(entry.1))
                    }
                }
            }
            ForEach(current.keys.sorted(), id: \.self) { key in
                if ScheduleMath.unusual(current[key] ?? 0, comparedTo: prior.map { $0[key] ?? 0 }) {
                    Label(BillCategory.find(key).name + "支出达到前三个月同期均值的两倍以上", systemImage: "exclamationmark.triangle").font(.subheadline)
                }
            }
        }
    }
}

struct YearReview: View {
    let rows: [TransactionRecord]
    let date: Date
    private let cal = Calendar.current
    var body: some View {
        let income = rows.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
        let cost = rows.reduce(0) { $0 + $1.netCost }
        let months = Dictionary(grouping: rows) { cal.component(.month, from: $0.occurredDate) }
        let total = months.mapValues { group in group.reduce(0) { $0 + $1.netCost } }
        Section("\(String(cal.component(.year, from: date))) 年度报告") {
            LabeledContent("有记录的月份", value: "\(months.count) 个月")
            if income > 0 {
                LabeledContent("结余率", value: String(format: "%.1f%%", Double(income-cost) / Double(income) * 100))
            }
            if let top = total.max(by: { $0.value < $1.value }) {
                LabeledContent("净支出最高 · \(top.key) 月", value: MoneyFormat.yuan(fromCents: top.value))
            }
            ReviewAction(title: "千问年度回顾", purpose: "year", amounts: Dictionary(grouping: rows, by: \.costCategory).mapValues { entries in entries.reduce(0) { $0 + $1.netCost } })
            DisclosureGroup("逐月收支") {
                ForEach(months.keys.sorted(), id: \.self) { month in
                    let records = months[month] ?? []
                    let value = records.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
                    NavigationLink { BillList(title: "\(month) 月", records: records) } label: {
                        VStack(alignment: .leading) {
                            Text("\(month) 月 · 净支出 " + MoneyFormat.yuan(fromCents: total[month] ?? 0))
                            Text("收入 " + MoneyFormat.yuan(fromCents: value)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct ReviewAction: View {
    let title: String
    let purpose: String
    let amounts: [String:Int]
    @State private var confirm = false
    @State private var waiting = false
    @State private var text = ""
    @State private var generation = UUID()
    var body: some View {
        let positive = amounts.filter { $0.value > 0 }
        if RemoteAIClassifier.isEnabled && !positive.isEmpty {
            Button { confirm = true } label: {
                Label(waiting ? "分析中…" : title, systemImage: "chart.bar")
            }.disabled(waiting)
                .confirmationDialog("仅向千问发送前五项分类和占比，不含金额、流水、照片、姓名或备注。需要新版 NAS 服务，可能消耗百炼额度。", isPresented: $confirm, titleVisibility: .visible) {
                    Button("发送分类占比") {
                        let sum = max(1, positive.values.reduce(0,+))
                        let pairs = positive.sorted { $0.value > $1.value }.prefix(5)
                        let shares = Dictionary(uniqueKeysWithValues: pairs.map { ($0.key,Int(Double($0.value)*100/Double(sum))) })
                        waiting = true
                        let token = generation
                        Task {
                            let result = await RemoteAIClassifier.shared.review(shares: shares, purpose: purpose)
                            guard generation == token else { return }
                            text = result
                            waiting = false
                        }
                    }
                }
                .onChange(of: amounts) { generation = UUID(); text = ""; waiting = false }
            if !text.isEmpty { Text(text).font(.subheadline) }
        }
    }
}
