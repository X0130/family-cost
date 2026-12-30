import SwiftUI
import Charts

private struct CostPart: Identifiable {
    let id: String
    let amount: Int
    var title: String { BillCategory.find(id).name }
}

struct SpendingDashboard: View {
    @Environment(\.ledgerAccent) private var accent
    let rows: [TransactionRecord]
    let date: Date
    let scope: ViewScope
    let familyLimit: Int
    let openCategory: (String) -> Void
    @AppStorage("fc_personal_limit") private var personal = 0
    @AppStorage("fc15_revision") private var revision = 0
    @State private var angle: Int?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private let calendar = Calendar.current
    private var total: Int { rows.reduce(0) { $0 + $1.netCost } }
    private var limit: Int { scope == .family ? familyLimit : scope == .personal ? personal : 0 }
    private func money(_ value:Int) -> String { MoneyFormat.yuan(fromCents:value) }
    private var parts: [CostPart] {
        Dictionary(grouping:rows,by:\.costCategory).compactMap { key, records -> CostPart? in
            let value = records.reduce(0) { $0 + $1.netCost }
            return value > 0 ? CostPart(id:key,amount:value) : nil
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
        let used = Set(rows.filter { $0.type == .expense || $0.feeCents > 0 }.map { calendar.startOfDay(for:$0.occurredDate) }).count
        Section("本月节奏") {
            NavigationLink(value:BillBreakdown.net) {
            HStack(spacing:20) {
                if limit > 0 {
                    let progress = max(0,Double(total)/Double(limit))
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.13),lineWidth:10)
                        Circle().trim(from:0,to:CGFloat(min(1,progress)))
                            .stroke(progress > 1 ? Color.orange : accent,style:StrokeStyle(lineWidth:10,lineCap:.round))
                            .rotationEffect(.degrees(-90)).animation(.snappy,value:progress)
                        Text(String(format:"%.0f%%",progress*100)).font(.headline.monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1)
                    }.frame(width:80,height:80).accessibilityLabel("预算使用率")
                }
                VStack(alignment:.leading,spacing:7) {
                    Text("无消费 \(max(0,elapsed-used)) 天").font(.headline)
                    if elapsed > 0 { Text("日均净支出 " + money(total/elapsed)) }
                    if yearMonth.contains(Date()) && limit > 0 {
                        Text("含今天日均可用 " + money(max(0,limit-total)/max(1,days-elapsed+1))).foregroundStyle(.tint)
                    }
                }.font(.subheadline.monospacedDigit())
            }.padding(.vertical,8)
            }
            if limit > 0 {
                NavigationLink(value:BillBreakdown.net) {
                    LabeledContent(total > limit ? "超出预算" : "剩余预算",value:money(abs(limit-total)))
                }
            }
            if yearMonth.contains(Date()) && elapsed > 0 && total > 0 {
                LabeledContent("按日均推算月底支出",value:money(Int(Double(total)*Double(days)/Double(elapsed))))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if scope != .all { categoryLimits }
        }
        if !parts.isEmpty { sectors }
        Section {
            ConsumptionMap(rows:rows,anchor:date)
            Ranking(rows:rows)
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
        NavigationLink("管理分类与预算") { CategoryStudio() }
    }
    private func category(at value: Int?, in list: [CostPart]) -> CostPart? {
        var end = 0
        for item in list {
            end += item.amount
            if (value ?? 0) < end { return item }
        }
        return list.first
    }
    private var sectors: some View {
        let list = parts
        let selected = category(at:angle,in:list)
        return Section("净支出去向") {
            let wide = sizeClass == .regular && typeSize <= .xLarge
            HStack(spacing:24) {
                Chart(list) { item in
                SectorMark(angle:.value("净支出",item.amount),innerRadius:.ratio(0.66),angularInset:1.5)
                    .cornerRadius(4)
                    .foregroundStyle(selected?.id == item.id ? accent : Color.secondary.opacity(item.amount > total / 10 ? 0.52 : 0.32))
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
                    VStack { Text(selected.title).font(.subheadline); Text(money(selected.amount)).font(.headline.monospacedDigit()) }
                        .frame(maxWidth:126,maxHeight:.infinity).lineLimit(1).minimumScaleFactor(0.6)
                        .allowsHitTesting(false)
                }
                }.frame(height:wide ? 250 : 210)
                if wide {
                    VStack(alignment:.leading,spacing:0) {
                        ForEach(Array(list.prefix(5))) { part in
                            Button { openCategory(part.id) } label: {
                                HStack {
                                    Text(part.title).lineLimit(1)
                                    Spacer()
                                    Text(money(part.amount)).fontWeight(.medium).monospacedDigit()
                                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                                }.frame(minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.frame(maxWidth:.infinity)
                }
            }
            if let selected {
                NavigationLink("查看「\(selected.title)」明细",value:BillBreakdown.category(selected.id))
            }
        }
    }
}

private struct ConsumptionMap: View {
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
        DisclosureGroup("消费热力图") {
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
            Text("颜色越深，净支出越高。点日期核对明细。").font(.caption)
        }
    }
}

private struct Ranking: View {
    let rows: [TransactionRecord]
    var body: some View {
        let bills = Dictionary(grouping:rows.filter { $0.netCost != 0 },by:\.merchant)
        let sums = bills.mapValues { $0.reduce(0) { $0 + $1.netCost } }
        let keys = sums.keys.filter { sums[$0,default:0] > 0 }.sorted { sums[$0,default:0] > sums[$1,default:0] }
        DisclosureGroup("商户排行榜") {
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
