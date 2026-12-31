import SwiftUI

struct QuoteSample: Equatable {
    let key: String
    let item: Holding
    let price: Decimal
    let units: Decimal
    let time: Date?
    let historical: DayMark?
    static func capture(_ rows:[LedgerHolding],book:PriceBook,active:Bool) -> [QuoteSample] {
        guard active else { return [] }
        let currency = PortfolioCurrency(usd:false,book:book)
        let now = Date()
        return rows.compactMap { row in
            let item = row.item
            guard let amount = MarketMath.number(item.units),
                  let value = item.kind == .other ? MarketMath.number(item.manual) : book.price(item.kind) else { return nil }
            return QuoteSample(key:row.markKey,item:item,price:value,units:amount,time:book.ticks[item.kind.rawValue]?.updatedAt,
                               historical:currency.dailyMark(row,stored:nil,now:now))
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
            guard let mark = sample.item.updatedMark(next[sample.key],price:sample.price,quantity:sample.units,
                                                    at:date,historical:sample.historical) else { continue }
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
    func summary(_ portfolio:PortfolioRows,usd:Bool = false) -> PortfolioSummary {
        PortfolioSummary(rows:portfolio.rows,incomplete:portfolio.incomplete,
                         currency:PortfolioCurrency(usd:usd,book:book),marks:marks)
    }

    func today(_ row:LedgerHolding,currency:PortfolioCurrency) -> PortfolioGain? {
        guard let mark = currency.dailyMark(row,stored:marks[row.markKey]) else { return nil }
        return PortfolioGain([mark],currency:currency)
    }
    @Published private(set) var busy = false
    @Published private(set) var lastAttempt = Date.distantPast
    @Published private(set) var failed = Set<String>()
    private var received = Set<String>()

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
        PortfolioCurrency(usd:usd,book:book).quoteStatus(kind,failed:failed,
            initial:lastAttempt == .distantPast && !received.contains(kind.rawValue))
    }
    func quoteNote(_ portfolio:PortfolioRows,usd:Bool) -> String? {
        let currency = PortfolioCurrency(usd:usd,book:book)
        var cached = 0, delayed = 0
        var fx: String?
        for row in portfolio.rows {
            let kind = row.item.kind
            guard let status = quoteStatus(kind,usd:usd), currency.value(row.item) != nil else { continue }
            switch status {
            case "上次缓存": cached += 1
            case "延迟报价": delayed += 1
            default: fx = status
            }
        }
        let notes = [cached > 0 ? "\(cached) 笔缓存" : nil,delayed > 0 ? "\(delayed) 笔延迟" : nil,fx].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator:" · ")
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
    private func publish(_ next:PriceBook,received:Set<String>) {
        guard !Task.isCancelled, let encoded = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(encoded,forKey:"market_cache_v1")
        self.received = received
        failed.subtract(received)
        book = next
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
        prior = book
        let (_,errors) = await MarketFeed.refresh(book,needsFX:needsFX,onUpdate:{ [weak self] next,symbols in
            await self?.publish(next,received:symbols)
        })
        guard !Task.isCancelled else { return }
        if needsFX && !errors.contains("汇率") { UserDefaults.standard.set(Date(),forKey:"market_fx_checked") }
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
    @AppStorage("portfolio.display.usd") private var usd = false
    var body: some View {
        let result = quotes.summary(portfolio,usd:usd)
        let currency = PortfolioCurrency(usd:usd,book:quotes.book)
        Button { showing = true } label: {
            HStack(spacing:10) {
                Image(systemName:"chart.line.uptrend.xyaxis").foregroundStyle(LedgerPalette.apricot).accessibilityHidden(true)
                LabeledContent {
                    if !hidden, result.count > 0 || result.incomplete {
                        VStack(alignment:.trailing,spacing:3) {
                            if let amount = result.value {
                                Text(currency.display(amount)).fontWeight(.medium).foregroundStyle(.primary)
                                if let gain = result.gain {
                                    HStack(spacing:4) {
                                        Text(result.partialGain ? "今日（部分）" : "今日").foregroundStyle(.secondary)
                                        Text(gain.amount).foregroundStyle(LedgerPalette.market(gain.change))
                                    }.font(.caption)
                                } else {
                                    Text(currency.nativeUSD && portfolio.items.contains(where:{ $0.kind.coinID != nil })
                                         ? "等待可比美元报价" : "今日盈亏待更新").font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Text("待估值").foregroundStyle(.secondary)
                            }
                        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    }
                } label: {
                    VStack(alignment:.leading,spacing:3) {
                        Text("理财账户").font(.body.weight(.medium))
                        if !hidden {
                            if result.incomplete {
                                Text("部分持仓读取失败").font(.caption).foregroundStyle(.secondary)
                            } else if result.partialValue {
                                Text("\(result.totals.count)/\(result.count) 笔已估值").font(.caption).foregroundStyle(.secondary)
                            } else if let note = quotes.quoteNote(portfolio,usd:usd) {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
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
    @State private var showPrices = false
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
            } header: {
                HStack {
                    Text(model.scope.rawValue + "持仓")
                    Spacer()
                    if !hidden && !portfolio.rows.isEmpty {
                        Button { showPrices.toggle() } label: {
                            Label(showPrices ? "收起单价" : "展开单价",systemImage:showPrices ? "chevron.up" : "chevron.down")
                                .font(.subheadline).frame(minHeight:44)
                        }
                    }
                }
            } footer: {
                if hidden { Text("在账户页显示金额后，可编辑或导入持仓。") }
            }
            Section {
                NavigationLink {
                    List {
                        Section("参考行情") {
                    if quotes.failed.contains(where:{ $0 != "汇率" }) && !busy {
                        Text("部分行情未更新，下拉可重试。")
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
                    Link("美元行情与日内参考价由 CoinLore 提供",destination:URL(string:"https://www.coinlore.com/")!)
                        .font(.caption)
                        }
                if !hidden {
                    DisclosureGroup("到价提醒") {
                        ForEach(InvestmentKind.quoted,id:\.self) { kind in QuoteLimit(kind:kind) }
                        Text("仅在应用内成功刷新行情时检查。到价提醒一次，价格回到设定值另一侧后可再次提醒。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                DisclosureGroup("盈亏与估值说明") {
                    Text("今日盈亏优先沿用本机的昨日末次报价或今日首次报价。只有一个报价时，数字货币可用本地当天零点起的首个历史价估算。当天新增或调整过数量的持仓，补算从变动后的首个历史价开始。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("调整数量本身不产生收益。仅统计有可比报价的当前持仓，不含已卖出收益。盈亏率为今日估算盈亏除以期初市值与日内增持估值之和。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !hidden {
                        ForEach(portfolio.rows) { row in
                            if let mark = currency.dailyMark(row,stored:quotes.marks[row.markKey]) {
                                LabeledContent(row.item.title + (mark.historicalBase == true ? " · 历史参考价" : " · 盈亏起点"),value:mark.anchor.formatted(.dateTime.month().day().hour().minute()))
                                    .font(.footnote)
                            }
                        }
                    }
                    Text(visibility + "美元模式下，数字货币和黄金使用美元报价，人民币盈亏和手动估值按当前参考汇率换算。缺少汇率时，数字货币可用两次美元报价估算。净资产和到价提醒仍以人民币计算。")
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
                    }.navigationTitle("行情与提醒").navigationBarTitleDisplayMode(.inline)
                        .refreshable { await quotes.refresh(manual: true) }
                } label: { Label("参考行情与提醒", systemImage: "chart.xyaxis.line") }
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
            ToolbarItem(placement:.topBarTrailing) {
                Menu {
                    Picker("显示币种", selection: $usd) {
                        Text("人民币 CNY").tag(false)
                        Text("美元 USD").tag(true)
                    }
                } label: { Text(usd ? "$ USD" : "¥ CNY").font(.subheadline.weight(.semibold)) }
                .accessibilityLabel(usd ? "当前显示美元，切换币种" : "当前显示人民币，切换币种")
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
    private func dailyGain(_ result:PortfolioGain,compact:Bool) -> some View {
        let color = LedgerPalette.market(result.change)
        let gain = HStack(spacing:4) {
            if compact { Text("今日").font(.caption).foregroundStyle(.secondary).accessibilityLabel("今日估算盈亏") }
            Text(result.amount).font(.subheadline.weight(.medium)).foregroundStyle(color)
                .contentTransition(.numericText())
        }
        let ratio = Text(result.percent).font(.caption).foregroundStyle(color)
        return ViewThatFits(in:.horizontal) {
            HStack(spacing:6) {
                gain
                if !result.percent.isEmpty { ratio }
            }
            VStack(alignment:.trailing,spacing:3) {
                gain
                if !result.percent.isEmpty { ratio }
            }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    private var summary: some View {
        let snapshot = portfolio
        let result = quotes.summary(snapshot,usd:usd)
        let title = !hidden && result.partialValue ? "已估市值" : "持仓总市值"
        return Section {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(title + " · " + currency.code).font(.subheadline)
                    Spacer()
                    if busy { ProgressView().controlSize(.small).accessibilityLabel("更新行情中") }
                    else if !hidden, let note = quotes.quoteNote(snapshot,usd:usd) {
                        Label(note,systemImage:"clock").font(.caption)
                    }
                }.foregroundStyle(.secondary)
                if result.count == 0 && !result.incomplete {
                    Text("暂无持仓").font(.title3.weight(.medium))
                } else {
                    Text(money(result.value))
                        .foregroundStyle(.primary)
                        .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1)
                        .contentTransition(.numericText())
                    if !hidden {
                        if result.incomplete {
                            Label("部分持仓读取失败，仅统计已估值的持仓",systemImage:"exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if result.partialValue {
                            Text("\(result.totals.count)/\(result.count) 笔已估值，缺少估值的持仓暂未计入")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let gain = result.gain {
                            let coverage = result.incomplete ? "部分" : "\(gain.count)/\(result.count) 笔"
                            LabeledContent(result.partialGain ? "今日盈亏 · " + coverage : "今日盈亏（估算）") {
                                dailyGain(gain,compact:false)
                            }.font(.subheadline)
                            if currency.nativeUSD {
                                Text("缺少汇率，按美元报价估算盈亏").font(.caption).foregroundStyle(.secondary)
                            } else if usd, let status = currency.fxStatus(failed:quotes.failed.contains("汇率")) {
                                Text("盈亏换算 · " + status).font(.caption).foregroundStyle(.secondary)
                            }
                        } else if result.value != nil {
                            let waiting = snapshot.items.contains { $0.kind.coinID != nil } ? "等待可比美元报价" : "今日盈亏待汇率更新"
                            Text(currency.nativeUSD ? waiting : "今日盈亏待下一次有效报价").font(.footnote).foregroundStyle(.secondary)
                        }
                        if !result.partialValue, let value = book.total(snapshot.items),value > 0 {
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
                if let price = currency.price(kind), let value = currency.unitPrice(price) {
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
    private func unitLabel(_ item:Holding) -> String? {
        let direct = item.kind == .other ? MarketMath.number(item.manual).flatMap(currency.fromYuan) : currency.price(item.kind)
        if let direct, let price = currency.unitPrice(direct) { return price + "/" + item.kind.unit }
        // A missing exchange rate should not obscure the original quote.
        let native = PortfolioCurrency(usd:!usd,book:book)
        let raw = item.kind == .other ? MarketMath.number(item.manual) : native.price(item.kind)
        guard let raw, let price = native.unitPrice(raw) else { return nil }
        return price + "/" + item.kind.unit
    }

    private func pendingGain(_ row:LedgerHolding) -> String {
        if currency.nativeUSD { return row.item.kind.coinID != nil ? "等待可比美元报价" : "盈亏待汇率更新" }
        if row.item.kind == .other { return "待更新单价" }
        if let tick = book.ticks[row.item.kind.rawValue], !Calendar.current.isDateInToday(tick.updatedAt) {
            return "等待今日报价"
        }
        return "待下一次报价"
    }

    private func position(_ row: LedgerHolding) -> some View {
        let item = row.item
        let value = currency.value(item)
        return Button { adjusting = row } label: {
            HStack(alignment:.top,spacing:10) {
                InvestmentIcon(kind:item.kind,size:32)
                LabeledContent {
                    VStack(alignment:.trailing,spacing:5) {
                        if hidden || value != nil {
                            Text(money(value)).font(.headline.monospacedDigit()).foregroundStyle(.primary)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        } else {
                            Text(unavailablePrice(item.kind)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !hidden, value != nil {
                            if let change = quotes.today(row,currency:currency) {
                                dailyGain(change,compact:true)
                            } else {
                                Text(pendingGain(row)).font(.caption).foregroundStyle(.secondary)
                            }
                            if let status = quotes.quoteStatus(item.kind,usd:usd) {
                                HStack(spacing:4) {
                                    Image(systemName:"clock").accessibilityHidden(true)
                                    Text(status)
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:5) {
                            Text(hidden ? item.kind.label : item.title).font(.body.weight(.medium)).lineLimit(2)
                            if model.scope == .all { Text(row.shared ? "家庭" : "我的").font(.caption).foregroundStyle(.secondary) }
                            if !hidden, item.kind == .other {
                                Text("手动").font(.caption).foregroundStyle(.secondary).accessibilityLabel("手动估值")
                            }
                        }
                        Text(hidden ? "••••" : item.units + " " + item.kind.unit).font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        if !hidden, showPrices, let unit = unitLabel(item) {
                            Text(unit).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.7).accessibilityLabel("单价 " + unit)
                        }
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
