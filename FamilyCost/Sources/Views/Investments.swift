import SwiftUI

struct QuoteSample: Equatable {
    let key: String
    let price: Decimal
    let units: Decimal
    let time: Date?
    static func capture(_ rows:[LedgerHolding],book:PriceBook,active:Bool) -> [QuoteSample] {
        guard active else { return [] }
        return rows.compactMap { row in
            let item = row.item
            guard let amount = MarketMath.number(item.units),
                  let value = item.kind == .other ? MarketMath.number(item.manual) : book.price(item.kind) else { return nil }
            return QuoteSample(key:row.markKey,price:value,units:amount,time:book.ticks[item.kind.rawValue]?.updatedAt)
        }
    }
}

@MainActor
final class WalletQuotes: ObservableObject {
    @Published private(set) var book: PriceBook
    private(set) var prior = PriceBook()
    @Published private(set) var marks = [String:DayMark]()
    @Published private(set) var feedback = ""
    @Published private(set) var samples = [String:[PricePoint]]()
    @Published private(set) var yields = [String:YieldHistory]()
    private let yieldKey = "fc18_yields"
    private let sampleKey = "market_samples_v1"
    private let dayKey = "market_day_marks_v1"

    func observe(_ rows:[LedgerHolding],scope:ViewScope,complete:Bool) {
        let now = Date()
        var next = marks
        var history = samples
        var gains = yields
        if complete {
            let keys = Set(rows.map(\.markKey))
            gains = gains.filter { key,_ in !scope.matches(family:key.hasPrefix("holding_")) || keys.contains(key) }
            history = history.filter { key,_ in !scope.matches(family:key.hasPrefix("holding_")) || keys.contains(key) }
            next = next.filter { key,_ in !scope.matches(family:key.hasPrefix("holding_")) || keys.contains(key) }
        }
        for sample in QuoteSample.capture(rows,book:book,active:true) {
            let date = sample.time ?? now
            guard date <= now.addingTimeInterval(60), Calendar.current.isDate(date,inSameDayAs:now) else { continue }
            var mark = next[sample.key] ?? DayMark(price:sample.price,units:sample.units,at:date)
            mark.record(price:sample.price,units:sample.units,at:date)
            next[sample.key] = mark
            gains[sample.key,default:YieldHistory()].append(mark)
            let point = PricePoint(date:date,price:sample.price)
            history[sample.key] = PricePoint.merging(point,into:history[sample.key] ?? [])
        }
        if gains != yields,let raw = try? JSONEncoder().encode(gains) {
            UserDefaults.standard.set(raw,forKey:yieldKey)
            yields = gains
        }
        if history != samples, let encoded = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(encoded,forKey:sampleKey)
            samples = history
        }
        guard next != marks, let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data,forKey:dayKey)
        marks = next
    }
    func dailyTotal(_ portfolio:PortfolioRows) -> Int? {
        guard !portfolio.incomplete, !portfolio.rows.isEmpty else { return nil }
        var sum = 0
        for row in portfolio.rows {
            guard let value = today(row) else { return nil }
            let result = sum.addingReportingOverflow(value)
            guard !result.overflow && result.partialValue != Int.min else { return nil }
            sum = result.partialValue
        }
        return sum
    }

    func today(_ row:LedgerHolding) -> Int? {
        guard row.item.value(book) != nil, let mark = marks[row.markKey] else { return nil }
        return mark.result(on:Date())
    }
    @Published private(set) var busy = false
    @Published private(set) var lastAttempt = Date.distantPast
    @Published private(set) var failed = Set<String>()

    init() {
        let data = UserDefaults.standard.data(forKey:"market_cache_v1") ?? Data()
        book = (try? JSONDecoder().decode(PriceBook.self,from:data)) ?? PriceBook()
        if let cache = UserDefaults.standard.data(forKey:sampleKey) {
            samples = (try? JSONDecoder().decode([String:[PricePoint]].self,from:cache)) ?? [:]
        }
        if let data = UserDefaults.standard.data(forKey:yieldKey) {
            yields = (try? JSONDecoder().decode([String:YieldHistory].self,from:data)) ?? [:]
        }
        if let saved = UserDefaults.standard.data(forKey:dayKey) {
            marks = (try? JSONDecoder().decode([String:DayMark].self,from:saved)) ?? [:]
        }
    }

    func stale(_ kind: InvestmentKind) -> Bool {
        quoteStatus(kind,usd:false) != nil
    }
    func quoteStatus(_ kind:InvestmentKind, usd:Bool) -> String? {
        PortfolioCurrency(usd:usd,book:book).quoteStatus(kind,failed:failed,initial:lastAttempt == .distantPast)
    }
    func timestamp(_ row:LedgerHolding, usd:Bool) -> String {
        let kind = row.item.kind
        let status = quoteStatus(kind,usd:usd)
        guard kind != .other else { return "手动估值" + (status.map { " · " + $0 } ?? "") }
        guard let tick = book.ticks[kind.rawValue] else { return "暂无报价" }
        let clock = tick.updatedAt.formatted(.dateTime.month().day().hour().minute())
        return clock + " · " + (status ?? "最新报价")
    }

    func didMove(_ source:LedgerHolding,to destination:LedgerHolding) {
        if source.item.kind == destination.item.kind {
            let mark = marks.removeValue(forKey:source.markKey)
            let series = samples.removeValue(forKey:source.markKey)
            let history = yields.removeValue(forKey:source.markKey)
            marks[destination.markKey] = mark
            samples[destination.markKey] = series
            yields[destination.markKey] = history
            let defaults = UserDefaults.standard
            if let encoded = try? JSONEncoder().encode(marks) { defaults.set(encoded,forKey:dayKey) }
            if let encoded = try? JSONEncoder().encode(samples) { defaults.set(encoded,forKey:sampleKey) }
            if let encoded = try? JSONEncoder().encode(yields) { defaults.set(encoded,forKey:yieldKey) }
        }
        notify(destination.shared ? "已移至家庭账本" : "已移至我的账本")
    }
    private var feedbackID = UUID()
    func notify(_ text:String) {
        let id = UUID()
        feedbackID = id
        feedback = text
        Task {
            try? await Task.sleep(for:.seconds(4))
            if feedbackID == id { feedback = "" }
        }
    }
    func refresh(manual:Bool = false) async {
        guard !busy else { if manual { notify("行情正在更新") }; return }
        let cooldown: TimeInterval = manual && !failed.isEmpty ? 5 : 30
        let remaining = cooldown - Date().timeIntervalSince(lastAttempt)
        if remaining > 0 {
            if manual { notify("刚刚已刷新，\(Int(ceil(min(30,remaining)))) 秒后可重试") }
            return
        }
        busy = true
        defer { busy = false }
        let needsFX = book.fx?.valid != true || Date().timeIntervalSince(UserDefaults.standard.object(forKey:"market_fx_checked") as? Date ?? .distantPast) > 3600
        let (fresh,errors) = await MarketFeed.refresh(book,needsFX:needsFX)
        guard !Task.isCancelled, let encoded = try? JSONEncoder().encode(fresh) else { return }
        if needsFX && !errors.contains("汇率") { UserDefaults.standard.set(Date(),forKey:"market_fx_checked") }
        UserDefaults.standard.set(encoded,forKey:"market_cache_v1")
        prior = book
        book = fresh
        lastAttempt = Date()
        failed = errors
        if manual { notify(errors.isEmpty ? "已查询行情" : "部分行情未更新，请查看参考行情") }
        if let message = QuoteLimit.check(self) { notify(message) }
    }
}

struct InvestmentLink: View {
    let portfolio: PortfolioRows
    @Binding var showing: Bool
    @ObservedObject var quotes: WalletQuotes
    @AppStorage("fc_hide_amounts") private var hidden = false
    private var delayed: Bool {
        portfolio.rows.contains { quotes.stale($0.item.kind) && $0.item.value(quotes.book) != nil }
    }
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing:10) {
                Image(systemName:"chart.line.uptrend.xyaxis").foregroundStyle(LedgerPalette.apricot).accessibilityHidden(true)
                LabeledContent {
                    if !hidden, !portfolio.rows.isEmpty {
                        VStack(alignment:.trailing,spacing:3) {
                            if !portfolio.incomplete, let amount = quotes.book.total(portfolio.items) {
                                Text(MoneyFormat.yuan(fromCents:amount)).fontWeight(.medium).foregroundStyle(.primary)
                                if let change = quotes.dailyTotal(portfolio) {
                                    Text("今日 " + MoneyFormat.yuan(fromCents:change,signed:true))
                                        .font(.caption).foregroundStyle(LedgerPalette.market(change))
                                }
                            } else {
                                Text("待估值").foregroundStyle(.secondary)
                            }
                        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    }
                } label: {
                    VStack(alignment:.leading,spacing:3) {
                        Text("理财账户").font(.body.weight(.medium))
                        if !hidden, delayed {
                            Text("缓存或延迟行情").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct InvestmentPage: View {
    @EnvironmentObject private var model: AppViewModel
    @ObservedObject var quotes: WalletQuotes
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc15_holdings") private var data = Data()
    @AppStorage("fc15_market_auto") private var auto = true
    @State private var editing: LedgerHolding?
    @AppStorage("portfolio.display.usd") private var usd = false
    @State private var importing = false
    private var currency: PortfolioCurrency { PortfolioCurrency(usd:usd,book:book) }
    @State private var adjusting: LedgerHolding?
    @State private var adding = false
    @State private var removing: LedgerHolding?
    private var portfolio: PortfolioRows { PortfolioRows(scope:model.scope,privateData:data,goals:model.savingsGoals) }
    private var visibility: String {
        switch model.scope {
        case .family: return "家庭持仓会同步给家人。"
        case .personal: return "个人持仓仅保存在本机。"
        case .all: return "家庭持仓会同步给家人，个人持仓仅保存在本机。"
        }
    }
    private var book: PriceBook { quotes.book }
    private var busy: Bool { quotes.busy }
    private func stale(_ kind: InvestmentKind) -> Bool { quotes.quoteStatus(kind,usd:usd) != nil }
    private func money(_ cents: Int?) -> String {
        if hidden { return currency.symbol + "****" }
        guard let cents else { return "待估值" }
        return currency.display(cents)
    }
    private func unavailablePrice(_ kind:InvestmentKind) -> String {
        if kind == .other { return usd && book.fx?.valid != true ? "缺少汇率" : "待估值" }
        if !usd, book.ticks[kind.rawValue] != nil, book.fx?.valid != true { return "缺少汇率" }
        if busy { return "查询中…" }
        return quotes.failed.contains(kind.rawValue) ? "暂未获取报价" : "暂无报价"
    }
    var body: some View {
        List {
            summary.listRowBackground(LedgerPalette.panel)
            Section {
                ForEach(portfolio.rows) { row in position(row).listRowBackground(LedgerPalette.panel) }
                HStack {
                    Button { adding = true } label: { Label("添加持仓",systemImage:"plus").frame(minHeight:44) }
                    Spacer()
                    Button { importing = true } label: { Label("截图更新",systemImage:"text.viewfinder").frame(minHeight:44) }
                        .disabled(hidden)
                }.buttonStyle(.borderless)
            } header: { Text(model.scope.rawValue + "持仓") } footer: {
                if hidden { Text("在账户页显示金额后，可编辑或导入持仓。") }
            }
            Section {
                DisclosureGroup("参考行情") {
                    if quotes.failed.contains(where:{ $0 != "汇率" }) && !busy {
                        Text("部分行情未更新。下拉可重试，缺少报价的持仓暂不计入净资产。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(InvestmentKind.quoted,id:\.self) { kind in ticker(kind) }
                    if let fx = book.fx, fx.valid {
                        LabeledContent("美元兑人民币",value:(quotes.failed.contains("汇率") ? "缓存 · " : "") + NSDecimalNumber(decimal:fx.rate).stringValue + " · " + fx.date)
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        LabeledContent("美元兑人民币",value:"暂无汇率").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("账户页每分钟刷新",isOn:$auto)
                    Text("美元报价按 Frankfurter 参考汇率折算，汇率非实时。USDT 按市场价估值。黄金按金衡盎司换算，不含工费与回收差价。")
                        .font(.caption).foregroundStyle(.secondary)
                    Link("Data provided by CoinGecko",destination:URL(string:"https://www.coingecko.com/en/api")!)
                        .font(.caption)
                }
                if !hidden {
                    DisclosureGroup("到价提醒") {
                        ForEach(InvestmentKind.quoted,id:\.self) { kind in QuoteLimit(kind:kind) }
                        Text("仅在应用内成功刷新行情时检查。到价提醒一次，价格回到设定值另一侧后可再次提醒。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                DisclosureGroup("盈亏与估值说明") {
                    Text("今日盈亏按本机记录的人民币单价估算，起点为昨日最后一次报价，缺失时用今日首次报价。调整数量本身不产生收益，此后按新数量计算。仅统计当前持仓，不含已卖出收益。盈亏率为今日估算盈亏除以期初市值与日内增持估值之和。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !hidden {
                        ForEach(portfolio.rows) { row in
                            if let mark = quotes.marks[row.markKey], Calendar.current.isDateInToday(mark.observed) {
                                LabeledContent(row.item.title + " · 盈亏起点",value:mark.anchor.formatted(.dateTime.month().day().hour().minute()))
                                    .font(.footnote)
                            }
                        }
                    }
                    Text(visibility + "美元模式下，数字货币和黄金使用美元报价，人民币盈亏和手动估值按当前参考汇率换算。净资产和到价提醒仍以人民币计算。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !hidden {
                        ForEach(portfolio.rows.filter { $0.item.kind == .other }) { row in
                            if let value = row.item.value(book), let cost = row.item.cost {
                                LabeledContent(row.item.title + " · 持有盈亏") {
                                    Text(currency.gain(value-cost)).foregroundStyle(LedgerPalette.market(value-cost))
                                }
                            }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(14)
        .contentMargins(.top,8,for:.scrollContent)
        .contentMargins(.bottom,90,for:.scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .modifier(LedgerWidth())
        .ledgerAlert(model)
        .navigationTitle("理财账户")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button { adding = true } label: { Image(systemName:"plus") }.accessibilityLabel("添加理财持仓")
                Button { usd.toggle() } label: {
                    Text(usd ? "¥ CNY" : "$ USD").font(.subheadline.weight(.semibold))
                }.accessibilityLabel(usd ? "切换到人民币" : "切换到美元")
            }
        }
        .refreshable { await quotes.refresh(manual:true) }
        .sheet(isPresented:$importing) {
            HoldingImport(scope:model.scope) { count,shared in
                quotes.notify("已更新" + (shared ? "家庭" : "我的") + "持仓 \(count) 项")
            }
        }
        .sheet(isPresented:$adding) { HoldingEditor() }
        .sheet(item:$adjusting) { entry in
            PositionPanel(row:entry,quotes:quotes)
        }
        .sheet(item:$editing) { entry in
            HoldingEditor(original:entry,onMoved:{ quotes.didMove(entry,to:$0) })
        }
        .confirmationDialog(removing?.shared == true ? "从家庭账本移除这笔持仓？家人的持仓列表也会更新。" : "从本机移除这笔持仓？",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { row in
            Button("移除持仓",role:.destructive) {
                do { try model.changePosition(row.item,shared:row.shared,original:row.item,remove:true) }
                catch { model.problem = error.localizedDescription }
            }
        }
    }
    private func rate(_ rows:[LedgerHolding],change:Int?) -> String {
        guard !hidden, let change, !rows.isEmpty else { return "" }
        var capital = Decimal(0)
        for row in rows {
            guard let value = quotes.marks[row.markKey]?.capital, value > 0 else { return "" }
            capital += value
        }
        let percent = Double(change) / NSDecimalNumber(decimal:capital).doubleValue
        guard percent.isFinite else { return "" }
        return String(format:"%+.2f%%",percent)
    }

    @ViewBuilder private func dailyGain(_ change:Int, rows:[LedgerHolding], compact:Bool) -> some View {
        let amount = currency.gain(change)
        let percent = rate(rows,change:change)
        if !hidden, amount != "—" {
            let color = LedgerPalette.market(change)
            let gain = HStack(spacing:4) {
                if compact { Text("今日").font(.caption).foregroundStyle(.secondary).accessibilityLabel("今日估算盈亏") }
                Text(amount).font(.subheadline.weight(.medium)).foregroundStyle(color)
                    .contentTransition(.numericText())
            }
            let ratio = Text(percent).font(.caption).foregroundStyle(color)
            ViewThatFits(in:.horizontal) {
                HStack(spacing:6) {
                    gain
                    if !percent.isEmpty { ratio }
                }
                VStack(alignment:.trailing,spacing:3) {
                    gain
                    if !percent.isEmpty { ratio }
                }
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
    }
    private var summary: some View {
        let snapshot = portfolio
        let items = snapshot.items
        let total = snapshot.incomplete ? nil : currency.total(items)
        let delayed = items.contains { stale($0.kind) && currency.value($0) != nil }
        return Section {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("持仓总市值 · " + currency.code).font(.subheadline)
                    Spacer()
                    if busy { ProgressView().controlSize(.small).accessibilityLabel("更新行情中") }
                    else if delayed { Label("缓存或延迟",systemImage:"clock").font(.caption) }
                }.foregroundStyle(.secondary)
                if items.isEmpty && !snapshot.incomplete {
                    Text("暂无持仓").font(.title3.weight(.medium))
                } else {
                    Text(money(total))
                        .foregroundStyle(.primary)
                        .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1)
                        .contentTransition(.numericText())
                    if snapshot.incomplete {
                        Label("部分持仓读取失败，暂不合计",systemImage:"exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !hidden {
                        if total == nil {
                            Label("缺少有效报价或汇率，暂不合计",systemImage:"exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if usd, book.fx?.valid != true {
                            Text("缺少汇率，暂无法估算今日盈亏").font(.footnote).foregroundStyle(.secondary)
                        } else if let day = quotes.dailyTotal(snapshot) {
                            LabeledContent("今日盈亏（估算）") {
                                dailyGain(day,rows:snapshot.rows,compact:false)
                            }.font(.subheadline)
                            if usd, let status = currency.fxStatus(failed:quotes.failed.contains("汇率")) {
                                Text("盈亏换算 · " + status).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let value = book.total(items),value > 0 {
                            let assets = model.visibleAccounts.reduce(Double(value)) { $0 + max(0,Double($1.currentBalanceCents)) }
                            Text("占" + model.scope.rawValue + "总资产 " + (Double(value)/assets).formatted(.percent.precision(.fractionLength(1))))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !quotes.feedback.isEmpty { Text(quotes.feedback).font(.caption).foregroundStyle(.secondary) }
            }.padding(.vertical,8)
        }
    }

    private func ticker(_ kind: InvestmentKind) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                InvestmentIcon(kind:kind, size:22)
                Text(kind.label).font(.body.weight(.medium))
                Spacer()
                if let price = currency.price(kind), let cents = MarketMath.cents(price) {
                    let value = price < 10 ? currency.symbol + price.formatted(.number.precision(.fractionLength(4))) : currency.display(cents)
                    let move = quotes.quoteStatus(kind,usd:usd) == nil ? currency.movement(kind,since:quotes.prior) : 0
                    let arrow = move > 0 ? "↑ " : move < 0 ? "↓ " : ""
                    Text(arrow + value + "/" + kind.unit).monospacedDigit().fontWeight(.medium)
                        .foregroundStyle(move == 0 ? Color.primary : LedgerPalette.market(move))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityLabel((move > 0 ? "较上次报价上涨，" : move < 0 ? "较上次报价下跌，" : "") + value + "/" + kind.unit)
                } else { Text(unavailablePrice(kind)).foregroundStyle(.secondary) }
            }
            if let tick = book.ticks[kind.rawValue] {
                let source = tick.feed?.rawValue ?? "Gold API"
                let status = quotes.quoteStatus(kind,usd:usd).map { $0 + " · " } ?? ""
                Text(status + source + " · " + tick.updatedAt.formatted(date:.abbreviated,time:.standard))
                    .font(.caption).foregroundStyle(.secondary)
                if currency.price(kind) == nil {
                    Text("$" + NSDecimalNumber(decimal:tick.price).stringValue + (kind == .gold ? "/金衡盎司" : "/枚")).font(.caption)
                }
            }
        }.padding(.vertical,3).accessibilityElement(children:.combine)
    }
    private func position(_ row: LedgerHolding) -> some View {
        let item = row.item
        let value = currency.value(item)
        return Button { adjusting = row } label: {
            HStack(spacing:10) {
                InvestmentIcon(kind:item.kind,size:32)
                LabeledContent {
                    VStack(alignment:.trailing,spacing:5) {
                        if hidden || value != nil {
                            Text(money(value)).font(.headline.monospacedDigit()).foregroundStyle(.primary)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        } else {
                            Text(unavailablePrice(item.kind)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !hidden, value != nil, let change = quotes.today(row) {
                            dailyGain(change,rows:[row],compact:true)
                        }
                    }
                } label: {
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:5) {
                            Text(hidden ? item.kind.label : item.title).font(.body.weight(.medium)).lineLimit(2)
                            if model.scope == .all { Text(row.shared ? "家庭" : "我的").font(.caption).foregroundStyle(.secondary) }
                            if !hidden, item.kind == .other {
                                Text("手动").font(.caption).foregroundStyle(.secondary).accessibilityLabel("手动估值")
                            } else if !hidden, value != nil, stale(item.kind) {
                                Image(systemName:"clock").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel("缓存或延迟行情")
                            }
                        }
                        Text(hidden ? "••••" : item.units + " " + item.kind.unit).font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }.contentShape(Rectangle()).padding(.vertical,6)
        }.buttonStyle(.plain).disabled(hidden)
        .accessibilityHint(hidden ? "" : "查看收益走势或调整持仓")
        .swipeActions(allowsFullSwipe:false) {
            if !hidden {
                Button(role:.destructive) { removing = row } label: {
                    Label("移除",systemImage:"trash").labelStyle(.iconOnly)
                }.tint(.red).accessibilityLabel("移除" + item.title + "持仓")
                Button { editing = row } label: {
                    Label("编辑",systemImage:"pencil").labelStyle(.iconOnly)
                }.tint(.gray).accessibilityLabel("编辑" + item.title + "持仓")
            }
        }
    }

}

struct PositionOwner: View {
    @Binding var shared: Bool
    @AppStorage("fc15_localOnly") private var localOnly = false
    var body: some View {
        if localOnly { LabeledContent("账本",value:"我的") }
        else {
            Picker("所属账本",selection:$shared) {
                Text("我的").tag(false)
                Text("家庭").tag(true)
            }
        }
    }
}

extension View {
    func confirmPositionMove(_ prompt:Binding<Bool>,shared:Bool,save:@escaping () -> Void) -> some View {
        confirmationDialog(shared ? "移至家庭账本？" : "移至我的账本？",isPresented:prompt,titleVisibility:.visible) {
            Button(shared ? "移至家庭并共享" : "移至我的账本",action:save)
            Button("取消",role:.cancel) {}
        } message: {
            Text(shared ? "名称、数量和估值信息将分享给家人。个人数量变动历史不会共享。"
                 : "家人的列表会移除这笔持仓，之后只保存在这台设备上。此前已共享的信息无法撤回。")
        }
    }
}

struct HoldingEditor: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let original: LedgerHolding?
    let onMoved: (LedgerHolding) -> Void
    let onSaved: () -> Void
    @State private var draft: Holding
    @State private var chooseFamily = false
    @State private var failure = ""
    @State private var confirmMove = false
    init(original:LedgerHolding? = nil,onMoved:@escaping (LedgerHolding) -> Void = { _ in },onSaved:@escaping () -> Void = {}) {
        self.original = original
        self.onMoved = onMoved
        self.onSaved = onSaved
        _chooseFamily = State(initialValue:original?.shared ?? false)
        _draft = State(initialValue:original?.item ?? Holding())
    }
    private var shared: Bool {
        original != nil || model.scope == .all ? chooseFamily : model.scope == .family
    }
    private func save() {
        draft.name = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            if let original, original.shared != shared {
                let moved = try model.movePosition(draft,from:original)
                onMoved(moved)
            } else {
                try model.changePosition(draft,shared:shared,original:original?.item)
            }
            onSaved()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
    private var hint: String? {
        if draft.kind == .other && draft.name.count > 30 { return "名称请控制在 30 个字内" }
        if draft.kind == .other && draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return "请输入产品名称" }
        if MarketMath.number(draft.units) == nil { return "请输入大于零的数量，最多 8 位小数" }
        if draft.kind == .other && draft.cost == nil { return "请输入人民币总成本，最多两位小数" }
        if draft.kind == .other && !draft.valid { return "请核对数量和当前单价" }
        return nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if original != nil || model.scope == .all {
                        PositionOwner(shared:$chooseFamily)
                    } else {
                        LabeledContent("账本",value:shared ? "家庭" : "我的")
                    }
                } footer: {
                    Text(shared ? "家庭成员可以查看和修改这笔持仓。" : "这笔持仓仅保存在本机。")
                }
                Section {
                    InvestmentPicker(selection:$draft.kind)
                    .onChange(of:draft.kind) {
                        if draft.kind != .other {
                            let same = original?.item.kind == draft.kind
                            draft.basis = same ? (original?.item.basis ?? "") : ""
                            draft.name = same ? (original?.item.name ?? "") : ""
                            draft.manual = ""
                        }
                    }
                    if draft.kind == .other { WalletField(title:"产品名称",text:$draft.name,prompt:"必填",numeric:false) }
                    WalletField(title:"数量（\(draft.kind.unit)）",text:$draft.units,prompt:"0")
                    if draft.kind == .other {
                        WalletField(title:"当前单价（元）",text:$draft.manual)
                        WalletField(title:"总成本（元）",text:$draft.basis)
                    }
                } footer: {
                    if let hint { Text(hint) }
                    else { Text("保存后计入净资产，不会从现金账户自动扣款。") }
                }
                if !failure.isEmpty { Label(failure,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
            }.navigationTitle(original == nil ? "添加持仓" : "编辑持仓").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        if let original, original.shared != shared { confirmMove = true }
                        else { save() }
                    }.disabled(hint != nil)
                }
            }
            .confirmPositionMove($confirmMove,shared:shared,save:save)
        }
    }
}
