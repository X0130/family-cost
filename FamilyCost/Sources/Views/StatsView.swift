import SwiftUI
import Charts

private enum ReportPeriod: String, CaseIterable {
    case day = "日", recentMonth = "近一月", month = "自然月", year = "年"
    case week = "周", quarter = "季", custom = "自定"
}

private struct SpendingGroup: Identifiable {
    let id: String
    let net: Int
}

// Navigate by filter, not by a captured array. The last row can be deleted and restored in place.
enum BillBreakdown: Hashable {
    case net, income, gross, refunds, balance, family, merchant(String), budget(String), day(Date)
    case cashFlow(DateInterval, String)
    case all, category(String), member(String), familyMember(String, String), large(Int)
}

struct StatsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var period: ReportPeriod = .recentMonth
    @State private var recentOffset = 0
    @State private var summarizeFlows = false
    @State private var dayAnchor = Date()
    @State private var today = Calendar.current.startOfDay(for: Date())
    @Environment(\.scenePhase) private var scenePhase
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
            case .recentMonth: shiftRecentMonth(step)
            case .day: shiftDay(step)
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
    @State private var selected: String?

    private var interval: DateInterval {
        let cal = Calendar.current
        let anchor = viewModel.selectedMonth
        switch period {
        case .recentMonth:
            return CashFlowSeries.recentMonth(through: today, offset: recentOffset, calendar: cal)
        case .day:
            return cal.dateInterval(of: .day, for: dayAnchor) ?? DateInterval(start: cal.startOfDay(for: dayAnchor), duration: 86400)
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

    private var summaryScale: CashFlowSeries.Scale? {
        switch period {
        case .day: return nil
        case .recentMonth, .month, .week: return .day
        case .quarter, .year: return .month
        case .custom:
            let count = Calendar.current.dateComponents([.day], from: interval.start, to: interval.end).day ?? 1
            if count < 2 { return nil }
            return count <= 62 ? .day : .month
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
                    periodPicker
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
                    if !hideAmounts, !displayed.isEmpty {
                        CashFlowChart(records: displayed, range: interval, summaryScale: summaryScale,
                                      summarize: $summarizeFlows)
                            .id("cashFlow-" + rangeID)
                    }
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
                    }
                    DisclosureGroup("更多报表") {
                        if period == .month && !hideAmounts && displayed.contains(where:{ $0.netCost != 0 }) {
                            ConsumptionMap(rows:displayed,anchor:viewModel.selectedMonth)
                            Ranking(rows:displayed)
                        }
                        NavigationLink { eventList } label: {
                            Label("专项消费 · 全部时间", systemImage: "tag")
                        }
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
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { HomeScopeMenu() }
                ToolbarItem(placement:.topBarTrailing) { ProfileButton() }
            }
            .refreshable { await viewModel.refreshFromCloud() }
        }
        .task(id: queryID) { await refreshReport() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in updateToday() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { updateToday() }
        }
    }

    private func updateToday() {
        let calendar = Calendar.current
        let newDay = calendar.startOfDay(for: Date())
        if calendar.isDate(dayAnchor, inSameDayAs: today) { dayAnchor = newDay }
        today = newDay
    }

    private func shiftDay(_ delta: Int) {
        if let date = Calendar.current.date(byAdding: .day, value: delta, to: dayAnchor) {
            dayAnchor = date
        }
    }

    private func shiftRecentMonth(_ delta: Int) {
        recentOffset = min(0, recentOffset + delta)
    }

    private func selectCustom(_ range: DateInterval) {
        customStart = range.start
        customEnd = Calendar.current.startOfDay(for: range.end.addingTimeInterval(-1))
        period = .custom
    }

    private func changePeriod(_ next: ReportPeriod) {
        let calendar = Calendar.current
        let month = viewModel.selectedMonth
        if next == .recentMonth { recentOffset = 0 }
        if period == .recentMonth && next == .day {
            dayAnchor = calendar.startOfDay(for: interval.end.addingTimeInterval(-1))
        }
        if (period == .day || period == .recentMonth) && (next == .month || next == .year) {
            let anchor = period == .recentMonth ? calendar.startOfDay(for: interval.end.addingTimeInterval(-1)) : dayAnchor
            if !calendar.isDate(month, equalTo: anchor, toGranularity: .month) {
                viewModel.selectedMonth = anchor
                viewModel.reload()
            }
        } else if next == .day && (period == .month || period == .year) {
            let range = interval
            if dayAnchor < range.start || dayAnchor >= range.end {
                dayAnchor = calendar.isDate(today, equalTo: month, toGranularity: period == .month ? .month : .year)
                    ? today : range.start
            }
        }
        period = next
    }

    private var periodPicker: some View {
        let main: [ReportPeriod] = [.day, .recentMonth, .month, .year]
        let options = main.contains(period) ? main : [.day, .recentMonth, period, .year]
        return HStack(spacing: 8) {
            Picker("时间范围", selection: Binding(get: { period }, set: changePeriod)) {
                ForEach(options, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Menu {
                ForEach(ReportPeriod.allCases.filter { !options.contains($0) }, id: \.self) { option in
                    Button(option.rawValue) { changePeriod(option) }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("更多时间范围")
            .accessibilityHint(ReportPeriod.allCases.filter { !options.contains($0) }.map(\.rawValue).joined(separator: "、"))
        }
    }

    private var showReports: Bool {
        period == .month || (period == .year && !hideAmounts && !displayed.isEmpty) || viewModel.scope != .personal
    }
    @ViewBuilder private var moreReports: some View {
                if period == .month && !hideAmounts {
                    SpendingDashboard(rows:displayed,date:viewModel.selectedMonth,scope:viewModel.scope,familyLimit:viewModel.familyBudgetCents,openCategory:{ chartDetail = $0 },review:true).id(rangeID)
                    let net = displayed.reduce(0) { $0 + $1.netCost }
                    if period == .month, renderedRange == rangeID, !hideAmounts, let previous {
                        let now = Calendar.current.isDate(viewModel.selectedMonth, equalTo: Date(), toGranularity: .month)
                        let change = net - previous
                        Text((now ? "较上月同期" : "较上月") + (change == 0 ? "持平" : (change > 0 ? "多 " : "少 ") + money(abs(change))))
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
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
                    if period != .month { NavigationLink("全部账单", value:BillBreakdown.all) }
                }
                if viewModel.scope == .all { members }
                if period == .month && hideAmounts {
                    Section {
                        Label("金额已隐藏，回到统计页点眼睛查看月度分析",systemImage:"eye.slash")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if period == .month {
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
        case .recentMonth:
            HStack(spacing: 0) {
                Button { shiftRecentMonth(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("前一个月")
                Button { selectCustom(interval) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                        Text(dateRange).monospacedDigit().minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(dateRange)
                .accessibilityHint("自定起止日期")
                Button { shiftRecentMonth(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.disabled(recentOffset == 0).accessibilityLabel("后一个月")
            }.buttonStyle(.plain)
        case .day:
            HStack(spacing: 0) {
                Button { shiftDay(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("前一天")
                Spacer(minLength: 0)
                DatePicker("选择日期", selection: $dayAnchor, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.compact)
                if !Calendar.current.isDateInToday(dayAnchor) {
                    Button("今天") { dayAnchor = Date() }
                        .frame(minWidth: 44, minHeight: 44)
                        .foregroundStyle(LedgerPalette.pine)
                }
                Spacer(minLength: 0)
                Button { shiftDay(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.accessibilityLabel("后一天")
            }.buttonStyle(.plain)
        case .custom:
            DatePicker("从", selection: $customStart, in: ...customEnd, displayedComponents: .date)
            DatePicker("至", selection: $customEnd, in: customStart..., displayedComponents: .date)
        case .week:
            DatePicker("所在周", selection: $weekAnchor, displayedComponents: .date)
        case .month:
            LedgerMonthPicker().frame(maxWidth: .infinity)
        case .quarter, .year:
            let step = period == .year ? 12 : 3
            HStack {
                Button { viewModel.shiftMonth(by: -step) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("上一期")
                Spacer()
                Text(period == .year ? interval.start.formatted(.dateTime.year()) : dateRange).font(.subheadline)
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
        case .cashFlow(let range, let title):
            BillList(title: title, records: displayed.filter {
                $0.occurredDate >= range.start && $0.occurredDate < range.end && ($0.type == .income || $0.netCost != 0)
            })
            .environment(\.cashFlowBreakdown, true)
        case .budget(let id):
            BillList(title:BillCategory.find(id).name,records:displayed.filter {
                $0.netCost != 0 && ($0.costCategory == id || BillCategory.find($0.costCategory).groupID == id)
            })
        case .large(let threshold):
            BillList(title: "大额支出", records: displayed.filter { $0.type == .expense && $0.amountCents >= threshold * 100 })
        case .familyMember(let id, let name):
            BillList(title: name, records: displayed.filter { $0.isFamilyBill && $0.netCost != 0 && $0.paidByMemberId == id })
        case .all:
            BillList(title: "全部账单", records: displayed)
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
                DisclosureGroup("全部账单 · \(rows.count) 笔") {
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
            if rest < 0 && viewModel.familyBudgetCents > 0 {
                NavigationLink("调整家庭月预算") { MonthlyBudgetEditor() }
            }
            if viewModel.familyBudgetCents > 0 {
                NavigationLink(value:BillBreakdown.family) {
                    LabeledContent(rest < 0 ? "超出预算" : "预算剩余",value:money(abs(rest)))
                }
                if Calendar.current.isDate(Date(), equalTo: viewModel.selectedMonth, toGranularity: .month) {
                    LabeledContent("剩余日均可用", value: money(insight.dailyRemainingCents))
                }
            }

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
        if renderedRange != key {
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

struct MonthlyBudgetEditor: View {
    var personal = false
    @AppStorage("fc_personal_limit") private var personalLimit = 0
    private var budget: Int { personal ? personalLimit : model.familyBudgetCents }
    private var valid: Bool { ((personal ? 0 : 1)...99_999_999_999).contains(cents ?? -1) }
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
                LabeledContent("当前月预算", value: budget > 0 ? MoneyFormat.display(budget, hidden: hidden) : "未设置")
                HStack {
                    Text("新月预算")
                    TextField("金额（元）", text: $input)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .focused($focused)
                }
            } footer: {
                Text(personal ? "个人预算仅保存在本机，填 0 关闭。" : "每个月共用这项预算，保存后会同步给家庭成员。")
            }
        }
        .navigationTitle(personal ? "个人月预算" : "家庭月预算")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let cents, valid else { return }
                    if personal {
                        personalLimit = cents
                        WidgetSnapshot.refresh(scope:model.scope)
                        dismiss()
                    } else {
                        model.updateFamilyBudget(yuan: Double(cents) / 100)
                        if model.problem == nil { dismiss() }
                    }
                }.disabled(!valid)
            }
        }
        .onAppear { focused = true }
    }
}
