import SwiftUI
import Charts
import UserNotifications

struct YieldHistory: Codable, Equatable {
    var daily = [DayMark]()
    var intraday = [DayMark]()
    mutating func append(_ mark:DayMark) {
        let cal = Calendar.current
        if let last = daily.last {
            guard last.observed <= mark.observed else { return }
            if cal.isDate(mark.observed,inSameDayAs:last.observed) { daily.removeLast() }
            else { intraday = [] }
        }
        daily.append(mark)
        daily = Array(daily.suffix(366))
        if intraday.last?.observed == mark.observed { intraday.removeLast() }
        intraday.append(mark)
        intraday = Array(intraday.suffix(1441))
    }

    struct Sample {
        let date: Date
        let sum: Double
        let percent: Double?
    }
    func series(_ days:Int) -> [Sample] {
        let cal = Calendar.current
        let start = cal.date(byAdding:.day,value:1-days,to:cal.startOfDay(for:Date())) ?? Date()
        var total = 0.0
        var factor: Double? = 1
        var points = [Sample]()
        for mark in (days == 1 ? intraday : daily) where mark.observed >= start {
            guard mark.observed > mark.anchor else { continue }
            let change = NSDecimalNumber(decimal:mark.change).doubleValue
            if days == 1 { total = change } else { total += change }
            if let capital = mark.capital, capital > 0, let previous = factor {
                factor = (days == 1 ? 1 : previous) * (1 + change / NSDecimalNumber(decimal:capital).doubleValue)
            } else { factor = nil }
            points.append(Sample(date:mark.observed,sum:total,percent:factor.map { ($0-1)*100 }))
        }
        return points
    }
}

struct ReturnChart: View {
    let history: YieldHistory
    let currency: PortfolioCurrency
    @State private var days = 7
    var body: some View {
        let points = history.series(days).compactMap { point -> YieldHistory.Sample? in
            guard let converted = currency.fromYuan(Decimal(point.sum)) else { return nil }
            return YieldHistory.Sample(date:point.date,sum:NSDecimalNumber(decimal:converted).doubleValue,percent:point.percent)
        }
        Picker("收益区间",selection:$days) {
            Text("今日").tag(1)
            Text("7 天").tag(7)
            Text("30 天").tag(30)
            Text("365 天").tag(365)
        }.pickerStyle(.segmented)
        if let last = points.last {
            let accent = LedgerPalette.market(last.sum)
            VStack(spacing:6) {
                LabeledContent("累计盈亏") {
                    Text(String(format:"%+.2f",last.sum) + " " + currency.code)
                        .font(.body.weight(.semibold)).foregroundStyle(accent)
                }
                if let rate = last.percent, rate.isFinite {
                    LabeledContent("收益率") {
                        Text(String(format:"%+.2f%%",rate)).foregroundStyle(LedgerPalette.market(rate))
                    }.font(.subheadline)
                }
            }.monospacedDigit()
            Chart {
                RuleMark(y:.value("基准",0)).foregroundStyle(.secondary.opacity(0.25))
                ForEach(points,id:\.date) { point in
                    LineMark(x:.value("时间",point.date),y:.value("累计盈亏",point.sum)).foregroundStyle(accent)
                    if points.count < 30 {
                        PointMark(x:.value("时间",point.date),y:.value("累计盈亏",point.sum)).foregroundStyle(accent)
                    }
                }
            }.frame(height:142)
            Text("按本机记录累计盈亏，收益率按日复合。缺失日期不补算，不含交易费用和已清仓项目。")
                .font(.caption).foregroundStyle(.secondary)
        } else if currency.usd && currency.book.fx?.valid != true {
            Text("缺少汇率，暂时无法换算美元收益。").font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("这段时间暂无可比较的报价。打开账户页可记录行情。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct QuoteLimit: View {
    let kind: InvestmentKind
    @State private var input = ""
    @State private var above = true
    @State private var hint = ""
    @AppStorage("fc18_price_rules") private var rules = Data()
    struct Rule: Codable {
        var value: Decimal
        var above: Bool
        var hit = false
    }
    private static func decode(_ data:Data) -> [String:Rule] {
        (try? JSONDecoder().decode([String:Rule].self,from:data)) ?? [:]
    }
    private func save(_ rule:Rule?) {
        var values = Self.decode(rules)
        values[kind.rawValue] = rule
        if let data = try? JSONEncoder().encode(values) { rules = data }
    }
    private var currentRule: Rule? { Self.decode(rules)[kind.rawValue] }
    private func threshold(_ rule:Rule) -> String {
        let direction = rule.above ? "≥ " : "≤ "
        let value = NSDecimalNumber(decimal:rule.value).stringValue
        let status = rule.hit ? " · 已触发" : ""
        return direction + value + " 元" + status
    }
    private func enable() {
        guard let number = MarketMath.number(input) else { hint = "请填写有效单价"; return }
        save(Rule(value:number,above:above))
        hint = "已保存，下次行情刷新时检查"
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = try? await center.requestAuthorization(options:[.alert,.sound])
            if granted != true { hint = "已保存，仅在应用内提示" }
        }
    }
    private var actions: some View {
        HStack {
            Button("保存提醒",action:enable)
            Spacer()
            if currentRule != nil {
                Button("关闭提醒",role:.destructive) { save(nil); hint = ""; input = "" }
            }
        }.buttonStyle(.borderless)
    }
    var body: some View {
        DisclosureGroup {
            Picker("方向",selection:$above) {
                Text("涨至").tag(true)
                Text("跌至").tag(false)
            }.pickerStyle(.segmented)
            WalletField(title:"单价（元/" + kind.unit + "）",text:$input,prompt:"0")
            actions
            if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary) }
        } label: {
            LabeledContent {
                if let rule = currentRule { Text(threshold(rule)).font(.subheadline.monospacedDigit()) }
            } label: { Text(kind.label) }
        }
        .onAppear {
            if let rule = currentRule {
                input = NSDecimalNumber(decimal:rule.value).stringValue
                above = rule.above
            }
        }
    }
    @MainActor static func check(_ quotes:WalletQuotes) -> String? {
        let key = "fc18_price_rules"
        guard let data = UserDefaults.standard.data(forKey:key) else { return nil }
        var values = decode(data)
        var hits = [String]()
        for kind in InvestmentKind.quoted {
            guard var rule = values[kind.rawValue], !quotes.stale(kind), let price = quotes.book.price(kind) else { continue }
            let hit = rule.above ? price >= rule.value : price <= rule.value
            if hit && !rule.hit { hits.append(kind.label) }
            rule.hit = hit
            values[kind.rawValue] = rule
        }
        if let updated = try? JSONEncoder().encode(values) { UserDefaults.standard.set(updated,forKey:key) }
        guard !hits.isEmpty else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "到价提醒"
        content.body = "参考行情达到设定条件，打开理财账户查看。"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil),withCompletionHandler:nil)
        return hits.joined(separator:"、") + " 已到达提醒价"
    }
}
