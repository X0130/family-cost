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
    @State private var days = 7
    var body: some View {
        let points = history.series(days)
        Picker("收益区间",selection:$days) {
            Text("日").tag(1)
            Text("周").tag(7)
            Text("月").tag(30)
            Text("年").tag(365)
        }.pickerStyle(.segmented)
        if let last = points.last {
            LabeledContent("区间累计盈亏",value:String(format:"%+.2f 元",last.sum))
            if let rate = last.percent, rate.isFinite { LabeledContent("估算收益率",value:String(format:"%+.2f%%",rate)) }
            Chart {
                RuleMark(y:.value("基准",0)).foregroundStyle(.secondary.opacity(0.25))
                ForEach(points,id:\.date) { point in
                LineMark(x:.value("时间",point.date),y:.value("累计盈亏",point.sum)).foregroundStyle(Color.accentColor)
                if points.count < 30 {
                    PointMark(x:.value("时间",point.date),y:.value("累计盈亏",point.sum)).foregroundStyle(Color.accentColor)
                }
                }
            }.frame(height:142)
            Text("共 \(points.count) 个本机采样点。按记录到的每日估算盈亏累计，收益率按日复合，缺失日期不补算。未包含交易费用和清仓项目。")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("等待可比较的行情。打开账户页后逐步积累，缺失日期不补算。").font(.footnote).foregroundStyle(.secondary)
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
    var body: some View {
        let rule = Self.decode(rules)[kind.rawValue]
        DisclosureGroup(kind.label + " · " + (rule.map { ($0.above ? "≥ " : "≤ ") + NSDecimalNumber(decimal:$0.value).stringValue + " 元" + ($0.hit ? " · 已触发" : "") } ?? "未设置")) {
            Picker("方向",selection:$above) { Text("涨至").tag(true); Text("跌至").tag(false) }.pickerStyle(.segmented)
            TextField("人民币 / " + kind.unit,text:$input).keyboardType(.decimalPad)
            HStack {
                Button("保存提醒") {
                    guard let number = MarketMath.number(input), number > 0 else { hint = "请填写有效单价"; return }
                    save(Rule(value:number,above:above))
                    hint = "已保存，下次行情刷新时检查"
                    Task {
                        let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                        if granted != true { hint = "已保存，仅在应用内提示" }
                    }
                }
                Spacer()
                if rule != nil { Button("关闭提醒",role:.destructive) { save(nil); hint = ""; input = "" } }
            }.buttonStyle(.borderless)
            if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary) }
        }.onAppear { if let rule { input = NSDecimalNumber(decimal:rule.value).stringValue; above = rule.above } }
    }
    @MainActor static func check(_ quotes:WalletQuotes) -> String? {
        let key = "fc18_price_rules"
        guard let data = UserDefaults.standard.data(forKey:key) else { return nil }
        var values = decode(data)
        var hits = [String]()
        for kind in [InvestmentKind.gold,.bitcoin] {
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
