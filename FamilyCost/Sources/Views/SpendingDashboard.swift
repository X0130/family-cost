import SwiftUI
import Charts

private struct CostPart: Identifiable {
    let id: String
    let amount: Int
    var title: String { BillCategory.find(id).name }
}

struct SpendingDashboard: View {
    @AppStorage("fc_color_amounts") private var colorAmounts = true
    @Environment(\.ledgerAccent) private var accent
    let rows: [TransactionRecord]
    let date: Date
    let scope: ViewScope
    let familyLimit: Int
    let openCategory: (String) -> Void
    var review = false
    @AppStorage("fc_personal_limit") private var personal = 0
    @AppStorage("fc15_revision") private var revision = 0
    @State private var angle: Int?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private let calendar = Calendar.current
    private var total: Int { rows.reduce(0) { $0 + $1.netCost } }
    private var limit: Int { scope == .family ? familyLimit : scope == .personal ? personal : 0 }
    private func money(_ value:Int) -> String { MoneyFormat.ledgerAmount(value) }
    private var parts: [CostPart] {
        Dictionary(grouping:rows,by:\.costCategory).compactMap { key, records -> CostPart? in
            let value = records.reduce(0) { $0 + $1.netCost }
            return value != 0 ? CostPart(id:key,amount:value) : nil
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
    private var yearMonth: DateInterval { calendar.dateInterval(of:.month,for:date) ?? DateInterval(start:date,duration:86400) }
    private var days: Int { calendar.range(of:.day,in:.month,for:date)?.count ?? 30 }
    private var elapsed: Int {
        if yearMonth.start > Date() { return 0 }
        return yearMonth.contains(Date()) ? calendar.component(.day,from:Date()) : days
    }
    var body: some View {
        let _ = revision
        let list = parts
        let spending = list.filter { $0.amount > 0 }
        let refunds = list.filter { $0.amount < 0 }
        if !review && !spending.isEmpty { breakdown(spending) }
        if !review && !refunds.isEmpty {
            Section {
                ForEach(refunds) { item in
                    NavigationLink(value:BillBreakdown.category(item.id)) {
                        LabeledContent(item.title, value:money(-item.amount)).monospacedDigit()
                    }
                }
            } header: { Text("分类净退款") } footer: {
                Text("净退款已从总支出扣除，不计入支出占比。")
            }
        }
        if review && !rows.isEmpty || !review && scope != .all {
            Section {
                if !review && limit > 0 {
                    NavigationLink(value:BillBreakdown.net) {
                        BudgetMeter(limit:limit,spent:total,month:date,hidden:false)
                    }
                }
                if review && !rows.isEmpty && elapsed > 0 {
                    let used = Set(rows.filter { $0.type == .expense || $0.feeCents > 0 }.map { calendar.startOfDay(for:$0.occurredDate) }).count
                    DisclosureGroup {
                        LabeledContent("无消费天数",value:"\(max(0,elapsed-used)) 天")
                        if yearMonth.contains(Date()) && total > 0 {
                            LabeledContent("按日均估算月底支出",value:money(Int(Double(total)*Double(days)/Double(elapsed))))
                        }
                    } label: {
                        LabeledContent("日均净支出",value:money(total/elapsed))
                    }
                }
                if !review && scope != .all { categoryLimits }
            }
        }
    }
    @ViewBuilder private var categoryLimits: some View {
        let budgets = BillCategory.all.filter { $0.type == .expense && CategoryPrefs.limit(scope == .family,$0.id) > 0 }
        if !budgets.isEmpty {
            DisclosureGroup("分类预算") {
                ForEach(budgets) { item in
                    let budget = CategoryPrefs.limit(scope == .family,item.id)
                    let sum = rows.filter { $0.costCategory == item.id || BillCategory.find($0.costCategory).groupID == item.id }.reduce(0) { $0 + $1.netCost }
                    NavigationLink(value:BillBreakdown.budget(item.id)) {
                    VStack {
                        LabeledContent(item.name,value:money(sum) + " / " + money(budget)).font(.footnote)
                        ProgressView(value:min(1,max(0,Double(sum)/Double(budget)))).tint(sum > budget ? Color.orange : accent)
                    }
                    }
                }
            }
        }
        if (limit > 0 && total > limit) || budgets.contains(where: { item in
            let sum = rows.filter { $0.costCategory == item.id || BillCategory.find($0.costCategory).groupID == item.id }.reduce(0) { $0 + $1.netCost }
            return sum > CategoryPrefs.limit(scope == .family,item.id)
        }) {
            NavigationLink("调整分类与预算") { CategoryStudio() }
        }
    }
    private func category(at value: Int?, in list: [CostPart]) -> CostPart? {
        var end = 0
        for item in list {
            end += item.amount
            if (value ?? 0) < end { return item }
        }
        return list.first
    }
    private func breakdown(_ list: [CostPart]) -> some View {
        let wide = sizeClass == .regular && typeSize <= .xLarge
        let sum = list.reduce(0) { $0 + $1.amount }
        let count = wide ? 5 : 3
        return Section("支出去向") {
            if wide {
                HStack(spacing:32) {
                    donut(list).frame(maxWidth:250)
                    VStack(spacing:12) {
                        ForEach(list.prefix(count)) { part in
                            categoryButton(part, sum:sum, first:part.id == list.first?.id)
                        }
                    }
                }.padding(.vertical,6)
            } else {
                ForEach(list.prefix(count)) { part in
                    categoryButton(part, sum:sum, first:part.id == list.first?.id)
                }
            }
            if list.count > count {
                DisclosureGroup("其余 \(list.count-count) 个分类") {
                    ForEach(list.dropFirst(count)) { part in
                        categoryButton(part, sum:sum, first:false)
                    }
                }
            }
            if !wide && list.count > 1 {
                DisclosureGroup("占比图") { donut(list) }
            }
        }
    }

    private func categoryButton(_ part: CostPart, sum: Int, first: Bool) -> some View {
        let ratio = Double(part.amount)/Double(max(sum,1))
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        return Button { openCategory(part.id) } label: {
            VStack(alignment:.leading,spacing:8) {
                layout {
                    HStack(spacing:8) {
                        Text(part.title).font(.body).lineLimit(2)
                        Text(ratio.formatted(.percent.precision(.fractionLength(0...1))))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if !typeSize.isAccessibilitySize { Spacer(minLength:0) }
                    HStack(spacing:6) {
                        Text(money(part.amount)).font(.body.weight(.medium).monospacedDigit())
                            .foregroundStyle(colorAmounts ? LedgerPalette.outflow : Color.primary)
                            .lineLimit(1).minimumScaleFactor(0.67)
                        Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }.layoutPriority(1)
                }
                ProgressView(value:ratio).tint(first ? accent : accent.opacity(0.48))
                    .accessibilityHidden(true)
            }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("查看分类明细")
    }

    private func donut(_ list: [CostPart]) -> some View {
        let selected = category(at:angle,in:list)
        return Chart(list) { item in
            SectorMark(angle:.value("净支出",item.amount),innerRadius:.ratio(0.68),angularInset:1.5)
                .cornerRadius(3)
                .foregroundStyle(selected?.id == item.id ? accent : Color.secondary.opacity(0.42))
                .accessibilityLabel(Text(item.title))
                .accessibilityValue(Text(money(item.amount)))
        }
        .chartLegend(.hidden).chartAngleSelection(value:$angle)
        .onChange(of:angle) { _,value in
            guard let value, let item = category(at:value,in:list) else { return }
            angle = nil
            openCategory(item.id)
        }
        .chartBackground { _ in
            if let selected {
                VStack(spacing:3) {
                    Text(selected.title).font(.footnote).foregroundStyle(.secondary)
                    Text(money(selected.amount)).font(.headline.monospacedDigit())
                }.frame(maxWidth:112).lineLimit(1).minimumScaleFactor(0.65)
                    .allowsHitTesting(false)
            }
        }.frame(height:210)
    }
}

struct ConsumptionMap: View {
    @Environment(\.ledgerAccent) private var accent
    let rows: [TransactionRecord]
    let anchor: Date
    private let c = Calendar.current
    var body: some View {
        let first = c.dateInterval(of:.month,for:anchor)?.start ?? anchor
        let pad = (c.component(.weekday,from:first)+5)%7
        let n = c.range(of:.day,in:.month,for:first)?.count ?? 30
        let daily = Dictionary(grouping:rows.filter { $0.netCost != 0 },by:{ c.startOfDay(for:$0.occurredDate) })
        let totals = daily.mapValues { $0.reduce(0) { $0 + $1.netCost } }
        let peak = max(1,totals.values.max() ?? 0)
        DisclosureGroup("消费日历") {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:7),spacing:4) {
                ForEach(["一","二","三","四","五","六","日"],id:\.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                ForEach(0..<(n+pad),id:\.self) { i in
                    if i < pad { Color.clear }
                    else if let day = c.date(byAdding:.day,value:i-pad,to:first) {
                        let amount = totals[day] ?? 0
                        let alpha = amount <= 0 ? 0.05 : 0.2 + 0.8 * sqrt(Double(amount)/Double(peak))
                        NavigationLink(value:BillBreakdown.day(day)) {
                            Text("\(i-pad+1)").font(.caption).frame(maxWidth:.infinity,minHeight:37)
                                .foregroundStyle(.primary)
                                .background(accent.opacity(alpha * 0.48),in:RoundedRectangle(cornerRadius:9))
                        }.buttonStyle(.plain).disabled(daily[day] == nil)
                            .accessibilityLabel(day.formatted(date:.numeric,time:.omitted) + MoneyFormat.yuan(fromCents:amount))
                    }
                }
            }
            Text("颜色越深，净支出越高").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct Ranking: View {
    let rows: [TransactionRecord]
    var body: some View {
        let bills = Dictionary(grouping:rows.filter { $0.netCost != 0 },by:\.merchant)
        let sums = bills.mapValues { $0.reduce(0) { $0 + $1.netCost } }
        let keys = sums.keys.filter { sums[$0,default:0] > 0 }.sorted { sums[$0,default:0] > sums[$1,default:0] }
        DisclosureGroup("商户净支出前十") {
            ForEach(Array(keys.prefix(10)),id:\.self) { name in
                NavigationLink(value:BillBreakdown.merchant(name)) {
                    LabeledContent(name,value:MoneyFormat.yuan(fromCents:sums[name] ?? 0))
                }
            }
            if keys.isEmpty { Text("暂无净支出") }
        }
    }
}

struct YearTrend: View {
    @Environment(\.ledgerAccent) private var accent
    let rows: [TransactionRecord]
    @State private var month: Int?
    var body: some View {
        let items = Dictionary(grouping:rows) { Calendar.current.component(.month,from:$0.occurredDate) }
        let totals = items.mapValues { $0.reduce(0) { $0 + $1.netCost } }
        Section("年度净支出趋势") {
            Chart(Array(1...12),id:\.self) { m in
                BarMark(x:.value("月份",m),y:.value("支出",Double(totals[m] ?? 0)/100))
                    .foregroundStyle(m == month ? accent : accent.opacity(0.4)).cornerRadius(4)
            }.frame(height:170).chartXSelection(value:$month)
            if let month, (1...12).contains(month) {
                NavigationLink { BillList(title:"\(month) 月",records:items[month] ?? []) } label: {
                    LabeledContent("\(month) 月",value:MoneyFormat.yuan(fromCents:totals[month] ?? 0))
                }
            } else { Text("轻点或滑动图表查看月份").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
