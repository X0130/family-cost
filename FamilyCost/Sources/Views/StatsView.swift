import SwiftUI
import Charts

private enum ReportPeriod: String, CaseIterable {
    case week = "周", month = "月", quarter = "季", year = "年", custom = "自定"
}

private struct SpendingGroup: Identifiable {
    let id: String
    let net: Int
}

// Navigate by filter, not by a captured array. The last row can be deleted and restored in place.
enum BillBreakdown: Hashable {
    case net, income, gross, refunds, balance, family, merchant(String), budget(String), day(Date)
    case all, category(String), member(String), familyMember(String, String), large(Int)
}

struct StatsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var showAddRecurring = false
    @State private var recordedToast: String?
    @State private var period: ReportPeriod = .month
    @State private var customStart = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var customEnd = Date()
    @State private var weekAnchor = Date()
    @State private var records: [TransactionRecord] = []
    @State private var trend: [MonthlyValue] = []
    @State private var previous: Int?
    @State private var comparisonRows: [TransactionRecord] = []
    @State private var chartDetail: String?
    @State private var failedRange: String?
    @State private var retry = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    private var biggestIncrease: SpendingGroup? {
        guard !comparisonRows.isEmpty, !hideAmounts, period == .month, renderedRange == rangeID else { return nil }
        var changes = [String:Int]()
        for tx in displayed where tx.netCost != 0 { changes[tx.costCategory,default:0] += tx.netCost }
        for tx in comparisonRows where tx.netCost != 0 && changes[tx.costCategory] != nil {
            changes[tx.costCategory,default:0] -= tx.netCost
        }
        guard let best = changes.max(by:{ $0.value < $1.value }), best.value > 0 else { return nil }
        return SpendingGroup(id:best.key,net:best.value)
    }
    private var periodSwipe: some Gesture {
        DragGesture(minimumDistance:26).onEnded { drag in
            let d = drag.translation
            guard abs(d.width) > 60 && abs(d.width) > abs(d.height)*2 else { return }
            let step = d.width < 0 ? 1 : -1
            let cal = Calendar.current
            switch period {
            case .month: viewModel.shiftMonth(by:step)
            case .year: viewModel.shiftMonth(by:12*step)
            case .quarter: viewModel.shiftMonth(by:3*step)
            case .week: weekAnchor = cal.date(byAdding:.day,value:7*step,to:weekAnchor) ?? weekAnchor
            case .custom:
                let days = cal.dateComponents([.day],from:interval.start,to:interval.end).day ?? 1
                if let a = cal.date(byAdding:.day,value:days*step,to:customStart),
                   let b = cal.date(byAdding:.day,value:days*step,to:customEnd) {
                    customStart = a
                    customEnd = b
                }
            }
        }
    }
    @State private var ask = false
    @State private var selected: String?

    private var interval: DateInterval {
        let cal = Calendar.current
        let anchor = viewModel.selectedMonth
        switch period {
        case .week:
            return cal.dateInterval(of: .weekOfYear, for: weekAnchor) ?? DateInterval(start: weekAnchor, duration: 86400)
        case .custom:
            let last = cal.startOfDay(for: customEnd)
            return DateInterval(start: cal.startOfDay(for: customStart), end: cal.date(byAdding: .day, value: 1, to: last) ?? customEnd)
        case .quarter:
            let month = cal.dateInterval(of: .month, for: anchor)?.start ?? anchor
            let offset = (cal.component(.month, from: month) - 1) % 3
            let start = cal.date(byAdding: .month, value: -offset, to: month) ?? month
            return DateInterval(start: start, end: cal.date(byAdding: .month, value: 3, to: start) ?? start)
        case .month, .year:
            return cal.dateInterval(of: period == .year ? .year : .month, for: anchor) ?? DateInterval(start: anchor, duration: 86400)
        }
    }

    private var displayed: [TransactionRecord] {
        if period == .month { return viewModel.transactions }
        return renderedRange == rangeID ? records : []
    }

    @State private var renderedRange = ""
    private var queryID: String { "\(viewModel.dataRevision)-\(rangeID)-\(retry)" }
    private var rangeID: String {
        "\(viewModel.scope.rawValue)-\(period.rawValue)-\(interval.start.timeIntervalSince1970)-\(interval.end.timeIntervalSince1970)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("时间范围", selection: $period) {
                        ForEach(ReportPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    periodControls
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))

                if period != .month && (renderedRange != rangeID || failedRange == rangeID) {
                    if failedRange == rangeID {
                        Button("重新加载统计") { retry += 1 }
                    } else {
                        ProgressView("正在读取账单…").frame(maxWidth:.infinity)
                    }
                } else {
                    overview.simultaneousGesture(periodSwipe)
                    if period == .month && !hideAmounts {
                        SpendingDashboard(rows:displayed,date:viewModel.selectedMonth,scope:viewModel.scope,familyLimit:viewModel.familyBudgetCents,openCategory:{ chartDetail = $0 }).id(rangeID)
                    } else if !displayed.isEmpty { categories }
                }
                Section {
                    if showReports {
                    NavigationLink {
                        List { moreReports }
                            .modifier(LedgerWidth())
                            .navigationTitle("趋势与复盘")
                            .contentMargins(.bottom,80,for:.scrollContent)
                    } label: { Label("趋势与复盘",systemImage:"chart.line.uptrend.xyaxis") }
                    }
                    if viewModel.scope != .personal {
                    NavigationLink { FamilyActivity() } label: { Label("家庭动态与周报",systemImage:"person.2") }
                    NavigationLink { recurringList } label: {
                        Label("家庭固定支出与订阅", systemImage: "calendar.badge.clock")
                    }
                    }
                    NavigationLink { eventList } label: {
                        Label("专项消费 · 全部时间", systemImage: "tag")
                    }
                }
            }
            .listSectionSpacing(14)
            .modifier(LedgerWidth())
            .contentMargins(.bottom,80,for:.scrollContent)
            .contentMargins(.top, 6, for: .scrollContent)
            .navigationTitle("统计")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item:$chartDetail) { id in
                BillList(title:BillCategory.find(id).name,records:displayed.filter { $0.costCategory == id && $0.netCost != 0 })
            }
            .navigationDestination(for: BillBreakdown.self) { reportDetail($0) }
            .navigationDestination(item: $metric) { reportDetail($0) }
            .sheet(isPresented: $ask) { AskLedger(initial: "") }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { ask = true } label: { Label("问账本", systemImage: "text.bubble") }.tint(.primary)
                }
                ToolbarItem(placement:.topBarLeading) { HomeScopeMenu() }
                ToolbarItem(placement:.principal) {
                    if period == .month { LedgerMonthPicker(compact:true,arrows:false) }
                    else { Text("统计").font(.headline) }
                }
                ToolbarItem(placement:.topBarTrailing) { ProfileButton() }
            }
            .refreshable { await viewModel.refreshFromCloud() }
        }
        .task(id: queryID) { await refreshReport() }
    }

    private var showReports: Bool {
        period == .month || (period == .year && !hideAmounts && !displayed.isEmpty) || viewModel.scope != .personal
    }
    @ViewBuilder private var moreReports: some View {
                if period == .month && !hideAmounts {
                    categories
                    LocalChecks(date:viewModel.selectedMonth,scope:viewModel.scope)
                }
                if period == .month && renderedRange == rangeID && !hideAmounts && !trend.isEmpty {
                    Section("近六个月净支出") {
                        MonthlyChart(values: trend, selection: $selected)
                        if let point = trend.first(where: { $0.id == selected }) {
                            Button("切换到 \(point.id)") {
                                viewModel.selectedMonth = point.date
                                viewModel.reload()
                                selected = nil
                            }
                        }
                    }
                }
                if period == .year && !hideAmounts && !displayed.isEmpty {
                    YearTrend(rows:displayed).id(rangeID)
                    YearReview(rows: displayed, date: viewModel.selectedMonth)
                }
                if period == .month && !hideAmounts {
                    SpendingReview(anchor: viewModel.selectedMonth, scope: viewModel.scope, rows: displayed)
                        .id(rangeID)
                }
                if viewModel.scope != .personal {
                    FamilyShares(rows: displayed)
                    if period != .month { NavigationLink("收支明细", value:BillBreakdown.all) }
                }
                if viewModel.scope == .all { members }
                if period == .month {
                    MonthlyComparison(scope:viewModel.scope,month:viewModel.selectedMonth)
                    MonthlyReview(rows: displayed, previous: previous, currentMonth: Calendar.current.isDate(viewModel.selectedMonth, equalTo: Date(), toGranularity: .month))
                        .id(rangeID + String(displayed.hashValue))
                }
                if viewModel.scope != .personal && period == .month {
                    familyOverview
                }
    }

    @ViewBuilder private var periodControls: some View {
        switch period {
        case .custom:
            DatePicker("从", selection: $customStart, in: ...customEnd, displayedComponents: .date)
            DatePicker("至", selection: $customEnd, in: customStart..., displayedComponents: .date)
        case .week:
            DatePicker("所在周", selection: $weekAnchor, displayedComponents: .date)
        case .month:
            EmptyView()
        case .quarter, .year:
            let step = period == .year ? 12 : 3
            HStack {
                Button { viewModel.shiftMonth(by: -step) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("上一期")
                Spacer()
                Text(dateRange).font(.subheadline)
                Spacer()
                Button { viewModel.shiftMonth(by: step) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.accessibilityLabel("下一期")
            }
            .buttonStyle(.plain)
        }
    }

    private var dateRange: String {
        let first = interval.start.formatted(date: .numeric, time: .omitted)
        let last = interval.end.addingTimeInterval(-1).formatted(date: .numeric, time: .omitted)
        return "\(first) – \(last)"
    }

    private func money(_ amount: Int) -> String {
        MoneyFormat.ledgerAmount(amount, hidden: hideAmounts)
    }

    @State private var metric: BillBreakdown?

    @ViewBuilder private func reportDetail(_ breakdown: BillBreakdown) -> some View {
        switch breakdown {
        case .net:
            BillList(title:"净支出",records:displayed.filter { $0.netCost != 0 })
        case .income:
            BillList(title:"收入",records:displayed.filter { $0.type == .income })
        case .gross:
            BillList(title:"消费及手续费",records:displayed.filter { $0.netCost > 0 })
        case .refunds:
            BillList(title:"退款",records:displayed.filter { $0.netCost < 0 })
        case .balance:
            BillList(title:"结余明细",records:displayed.filter { $0.type == .income || $0.netCost != 0 })
        case .family:
            BillList(title:"家庭预算明细",records:displayed.filter { $0.isFamilyBill && $0.netCost != 0 })
        case .merchant(let name):
            BillList(title:name,records:displayed.filter { $0.merchant == name && $0.netCost != 0 })
        case .day(let day):
            BillList(title:day.formatted(.dateTime.month().day()),records:displayed.filter {
                Calendar.current.isDate($0.occurredDate,inSameDayAs:day) && $0.netCost != 0
            })
        case .budget(let id):
            BillList(title:BillCategory.find(id).name,records:displayed.filter {
                $0.netCost != 0 && ($0.costCategory == id || BillCategory.find($0.costCategory).groupID == id)
            })
        case .large(let threshold):
            BillList(title: "大额支出", records: displayed.filter { $0.type == .expense && $0.amountCents >= threshold * 100 })
        case .familyMember(let id, let name):
            BillList(title: name, records: displayed.filter { $0.isFamilyBill && $0.netCost != 0 && $0.paidByMemberId == id })
        case .all:
            BillList(title: "收支明细", records: displayed)
        case .category(let id):
            BillList(title: BillCategory.find(id).name,
                     records: displayed.filter { $0.netCost != 0 && $0.costCategory == id })
        case .member(let name):
            BillList(title: name, records: displayed.filter { $0.netCost != 0 && $0.paidByName == name })
        }
    }

    private func metricButton(_ label: String, _ amount: Int, _ route: BillBreakdown) -> some View {
        Button { metric = route } label: {
            VStack(alignment:.leading, spacing:4) {
                HStack(spacing:4) {
                    Text(label)
                    Image(systemName:"chevron.right").font(.caption2).accessibilityHidden(true)
                }.font(.subheadline).foregroundStyle(.secondary)
                Text(money(amount)).font(.body.weight(.medium).monospacedDigit())
                    .foregroundStyle(hideAmounts || amount == 0 ? Color.primary : amount < 0 ? LedgerPalette.outflow : route == .income ? LedgerPalette.pine : LedgerPalette.balance)
                    .lineLimit(1).minimumScaleFactor(0.62)
            }
            .frame(maxWidth:.infinity, minHeight:48, alignment:.leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var totals: some View {
        let rows = displayed
        let net = rows.reduce(0) { $0 + $1.netCost }
        let income = rows.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:12)) : AnyLayout(HStackLayout(spacing:14))
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(period == .week ? "净支出 · " + dateRange : "净支出").font(.subheadline)
                Spacer(minLength:0)
                Button { hideAmounts.toggle() } label: {
                    Image(systemName:hideAmounts ? "eye.slash" : "eye")
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
            }.foregroundStyle(.secondary)
            Button { metric = .net } label: {
                HStack {
                    Text(money(net))
                        .foregroundStyle(hideAmounts || net == 0 ? Color.primary : net > 0 ? LedgerPalette.outflow : LedgerPalette.pine)
                        .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.secondary)
                }.frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看净支出明细")
            if period == .month, renderedRange == rangeID, !hideAmounts, let previous {
                let now = Calendar.current.isDate(viewModel.selectedMonth, equalTo: Date(), toGranularity: .month)
                let change = net - previous
                Text((now ? "较上月同期" : "较上月") + (change == 0 ? "持平" : (change > 0 ? "多 " : "少 ") + money(abs(change))))
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Divider().padding(.vertical,6)
            layout {
                metricButton("收入",income,.income)
                metricButton("结余",income-net,.balance)
            }
        }.padding(.bottom,6)
    }

    private var overview: some View {
        let rows = displayed
        let net = rows.reduce(0) { $0 + $1.netCost }
        let gross = rows.reduce(0) { $0 + max(0, $1.netCost) }
        return Section {
            totals.listRowBackground(LedgerPalette.panel)
            if rows.isEmpty {
                Text("这段时间还没有账单").font(.subheadline).foregroundStyle(.secondary)
            } else {
                DisclosureGroup("收支明细 · \(rows.count) 笔") {
                    NavigationLink(value:BillBreakdown.gross) { LabeledContent("消费及手续费", value:money(gross)) }
                    NavigationLink(value:BillBreakdown.refunds) { LabeledContent("退款", value:money(gross - net)) }
                    if let rise = biggestIncrease {
                        NavigationLink(value:BillBreakdown.category(rise.id)) {
                            LabeledContent("增长最多 · " + BillCategory.find(rise.id).name,
                                           value:MoneyFormat.yuan(fromCents:rise.net,signed:true))
                        }
                    }
                    NavigationLink("查看全部", value: BillBreakdown.all)
                }
            }
        }
    }

    private func grouped(by key: KeyPath<TransactionRecord, String>) -> [SpendingGroup] {
        let items = Dictionary(grouping: displayed.filter { $0.netCost != 0 }, by: { $0[keyPath: key] })
        return items.map { id, rows in
            SpendingGroup(id: id, net: rows.reduce(0) { $0 + $1.netCost })
        }.sorted { $0.net > $1.net }
    }

    private var categories: some View {
        let groups = grouped(by: \.costCategory)
        let total = max(1, groups.reduce(0) { $0 + max(0, $1.net) })
        return Section("支出分类") {
            if groups.isEmpty { Text("这段时间暂无支出").foregroundStyle(.secondary) }
            ForEach(groups) { group in
                let category = BillCategory.find(group.id)
                NavigationLink(value: BillBreakdown.category(group.id)) {
                    VStack(spacing: 8) {
                        HStack {
                            Label(category.name, systemImage: category.symbol)
                            Spacer()
                            Text(money(group.net)).monospacedDigit()
                        }
                        if !hideAmounts && group.net > 0 {
                            ProgressView(value: Double(group.net) / Double(total))
                        }
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    private var members: some View {
        let groups = grouped(by: \.paidByName)
        return Section("全部账本 · 按付款人") {
            if groups.isEmpty { Text("暂无成员支出").foregroundStyle(.secondary) }
            ForEach(groups) { group in
                NavigationLink(value: BillBreakdown.member(group.id)) {
                    LabeledContent(group.id, value: money(group.net))
                }
            }
        }
    }

    private var familyOverview: some View {
        let insight = viewModel.familyHealthInsight
        let rest = viewModel.familyBudgetCents - insight.thisMonthExpenseCents
        return Section("家庭概览") {
            NavigationLink {
                MonthlyBudgetEditor()
            } label: {
                LabeledContent("家庭月预算", value: viewModel.familyBudgetCents > 0 ? money(viewModel.familyBudgetCents) : "未设置")
            }
            if viewModel.familyBudgetCents > 0 {
                NavigationLink(value:BillBreakdown.family) {
                    LabeledContent(rest < 0 ? "超出预算" : "预算剩余",value:money(abs(rest)))
                }
                if Calendar.current.isDate(Date(), equalTo: viewModel.selectedMonth, toGranularity: .month) {
                    LabeledContent("剩余日均可用", value: money(insight.dailyRemainingCents))
                }
            }
            LabeledContent("每月固定支出", value: money(insight.fixedMonthlyCents))
            if insight.topCategoryCents > 0 {
                LabeledContent("最大支出 · \(insight.topCategoryName)", value: money(insight.topCategoryCents))
            }
        }
    }

    private func refreshReport() async {
        let dates = interval
        let scope = viewModel.scope
        let monthly = period == .month
        let key = rangeID
        failedRange = nil
        if renderedRange != rangeID || !monthly {
            renderedRange = ""
            selected = nil
            records = []
            trend = []
            previous = nil
            comparisonRows = []
        }
        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> ([TransactionRecord], [MonthlyValue], [TransactionRecord]) in
                let cal = Calendar.current
                let db = DatabaseManager.shared
                guard monthly, let start = cal.date(byAdding: .month, value: -5, to: dates.start) else {
                    return (try db.fetchTransactions(scope: scope, interval: dates), [], [])
                }
                let range = DateInterval(start: start, end: dates.end)
                let rows = try db.fetchTransactions(scope: scope, interval: range)
                let months = MonthlyValue.series(ending: dates.start, rows: rows) { $0.netCost }
                guard let last = cal.date(byAdding: .month, value: -1, to: dates.start) else { return ([], months, []) }
                var cutoff = dates.start
                if cal.isDate(dates.start, equalTo: Date(), toGranularity: .month) {
                    let days = cal.component(.day, from: Date())
                    cutoff = min(cutoff, cal.date(byAdding: .day, value: days, to: last) ?? cutoff)
                }
                let comparison = rows.filter { $0.occurredDate >= last && $0.occurredDate < cutoff }
                return ([], months, comparison)
            }.value
            guard !Task.isCancelled, key == rangeID else { return }
            renderedRange = key
            (records, trend, comparisonRows) = result
            previous = comparisonRows.isEmpty ? nil : comparisonRows.reduce(0) { $0 + $1.netCost }
        } catch {
            if !Task.isCancelled, key == rangeID {
                failedRange = key
                viewModel.problem = error.localizedDescription
            }
        }
    }

    private var recurringList: some View {
        List {
            Section {
                if viewModel.recurringItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            #if !FAMILY_TESTFLIGHT
                            Button("导入常见模板") {
                                viewModel.importStarterRecurringTemplates()
                            }
                            .buttonStyle(.borderedProminent)

                            #endif
                            Button("添加固定支出") {
                                showAddRecurring = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(viewModel.recurringItems) { item in
                        let days = item.daysUntilNextDue()
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                    if days <= 3 {
                                        Text(days == 0 ? "今天到期" : "\(days) 天后到期")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(days == 0 ? Color.orange : Color.secondary)
                                    }
                                }
                                Text((item.annualMonth.map { "每年\($0)月" } ?? "每月") + "\(item.billingDay)日 · 月均 \(money(item.monthlyEquivalentCents))")
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(money(item.amountCents))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                Button("入账") {
                                    viewModel.recordRecurringItemNow(item)
                                    guard viewModel.problem == nil else { return }
                                    recordedToast = "已将「\(item.name)」记入家庭账本"
                                }
                                .font(.subheadline.weight(.medium))
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 2)
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.deleteRecurringItem(item)
                            } label: {
                                Label("移除该固定支出", systemImage: "trash")
                            }
                        }
                        AutoBillSwitch(item: item)
                    }
                }

                if let recordedToast {
                    Text(recordedToast)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                if !viewModel.recurringItems.isEmpty {
                    Text("月均 \(money(viewModel.monthlyFixedCostCents))").font(.subheadline.monospacedDigit())
                }
            } footer: {
                Text("每项只在一台设备开启自动入账。启动或回到前台时补记到期账单，不关联账户，也不发起付款。")
            }

        }
        .navigationTitle("固定支出与订阅")
        .modifier(LedgerWidth())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAddRecurring = true } label: { Image(systemName: "plus") }.accessibilityLabel("添加固定支出")
            }
        }
        .sheet(isPresented: $showAddRecurring) {
            AddRecurringSheet().presentationDetents([.medium, .large])
        }
    }

    private var eventList: some View {
        List {
            if viewModel.eventTagSummaries.isEmpty {
                ContentUnavailableView("暂无专项消费", systemImage: "tag", description: Text("给账单添加标签，跨月汇总旅行、装修等开销。"))
            }
            ForEach(viewModel.eventTagSummaries) { item in
                LabeledContent("\(item.tag) · \(item.count) 笔", value: money(item.totalExpenseCents))
            }
        }
        .navigationTitle("专项消费 · 全部时间")
    }
}

struct MonthlyValue: Identifiable {
    let date: Date
    let cents: Int
    var id: String { date.formatted(.dateTime.year().month()) }
    var label: String { date.formatted(.dateTime.month(.abbreviated)) }

    static func series(ending: Date, rows: [TransactionRecord],
                       amount: (TransactionRecord) -> Int) -> [MonthlyValue] {
        let cal = Calendar.current
        return (-5...0).compactMap { offset in
            guard let date = cal.date(byAdding: .month, value: offset, to: ending),
                  let range = cal.dateInterval(of: .month, for: date) else { return nil }
            let sum = rows.reduce(0) { total, tx in
                total + (tx.occurredDate >= range.start && tx.occurredDate < range.end ? amount(tx) : 0)
            }
            return MonthlyValue(date: range.start, cents: sum)
        }
    }
}

struct MonthlyChart: View {
    @Environment(\.ledgerAccent) private var accent
    let values: [MonthlyValue]
    @Binding var selection: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let point = values.first(where: { $0.id == selection }) ?? values.last {
                Text("\(point.id)  \(MoneyFormat.yuan(fromCents: point.cents))").font(.subheadline.monospacedDigit())
            }
            Chart(values) { point in
                BarMark(x: .value("月份", point.label), y: .value("金额", Double(point.cents) / 100))
                    .cornerRadius(5)
                    .foregroundStyle(point.id == (selection ?? values.last?.id) ? accent : Color.secondary.opacity(0.38))
            }
            .frame(height: 160)
            .chartXSelection(value: Binding<String?>(
                get: { values.first { $0.id == selection }?.label },
                set: { label in
                    if let point = values.first(where: { $0.label == label }) { selection = point.id }
                }
            ))
        }
        .padding(.vertical, 6)
    }
}

private struct MonthlyBudgetEditor: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var input = ""
    @FocusState private var focused: Bool

    private var cents: Int? {
        MoneyFormat.parse(input.replacingOccurrences(of: ",", with: "."))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("当前月预算", value: model.familyBudgetCents > 0 ? MoneyFormat.display(model.familyBudgetCents, hidden: hidden) : "未设置")
                HStack {
                    Text("新月预算")
                    TextField("金额（元）", text: $input)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .focused($focused)
                }
            } footer: {
                Text("每个月共用这项预算，保存后会同步给家庭成员。")
            }
        }
        .navigationTitle("家庭月预算")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let cents, cents > 0 else { return }
                    model.updateFamilyBudget(yuan: Double(cents) / 100)
                    if model.problem == nil { dismiss() }
                }
                .disabled((cents ?? 0) <= 0)
            }
        }
        .onAppear { focused = true }
    }
}

private struct AddRecurringSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var amountText = ""
    @State private var cycle: RecurringCycle = .monthly
    @State private var billingDay = 10
    @State private var billingMonth = Calendar.current.component(.month, from: Date())
    @State private var categoryId = "utilities"

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("名称") {
                    TextField("房贷、车险或订阅", text: $name).multilineTextAlignment(.trailing)
                }
                LabeledContent("金额（元）") {
                    TextField("0.00", text: $amountText).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).monospacedDigit()
                }
                Picker("扣款周期", selection: $cycle) {
                    ForEach(RecurringCycle.allCases, id: \.self) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                if cycle == .yearly { Stepper("每年 \(billingMonth) 月", value: $billingMonth, in: 1...12) }
                Stepper("扣款日 \(billingDay) 日", value: $billingDay, in: 1...31)
                if billingDay > 28 {
                    Text("当月没有这一天时，按月末记账").font(.footnote).foregroundStyle(.secondary)
                }
                CategoryButton(kind: .expense, value: categoryId) { categoryId = $0 }
            }
            .navigationTitle("新建固定支出")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        viewModel.addRecurringItem(
                            name: name,
                            amountYuan: Double(amountText) ?? 0,
                            cycle: cycle,
                            billingDay: billingDay, billingMonth: billingMonth,
                            categoryId: categoryId
                        )
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (Double(amountText) ?? 0) <= 0)
                }
            }
        }
    }
}

private struct AutoBillSwitch: View {
    let item: RecurringItem
    @EnvironmentObject private var model: AppViewModel
    @State private var on = false
    private var key: String { "fc_recurring_start_" + item.id }
    var body: some View {
        Toggle("自动入账 · " + item.name, isOn: Binding(get: { on }, set: { value in
            on = value
            if value {
                UserDefaults.standard.set(Date(), forKey: key)
                model.runScheduledBills()
            } else { UserDefaults.standard.removeObject(forKey: key) }
        })).font(.footnote)
        .onAppear { on = UserDefaults.standard.object(forKey: key) != nil }
    }
}
