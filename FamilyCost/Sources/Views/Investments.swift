import SwiftUI

@MainActor
final class WalletQuotes: ObservableObject {
    @Published private(set) var book: PriceBook
    @Published private(set) var busy = false
    @Published private(set) var lastAttempt = Date.distantPast
    @Published private(set) var warning = ""
    @Published private(set) var failed = Set<String>()

    init() {
        let data = UserDefaults.standard.data(forKey:"market_cache_v1") ?? Data()
        book = (try? JSONDecoder().decode(PriceBook.self,from:data)) ?? PriceBook()
    }

    func stale(_ kind: InvestmentKind) -> Bool {
        if kind == .other { return false }
        guard let tick = book.ticks[kind.rawValue], let day = book.fx?.day else { return true }
        return failed.contains(kind.rawValue) || failed.contains("汇率") || Date().timeIntervalSince(tick.updatedAt) > 300 || Date().timeIntervalSince(day) > 4*86400 || lastAttempt == .distantPast
    }
    func refresh() async {
        guard !busy, Date().timeIntervalSince(lastAttempt) >= 5 else { return }
        busy = true
        defer { busy = false }
        var fresh = book
        var errors = Set<String>()
        let needsFX = fresh.fx == nil || Date().timeIntervalSince(UserDefaults.standard.object(forKey:"market_fx_checked") as? Date ?? .distantPast) > 3600
        if needsFX {
            do {
                let fx = try await PriceBook.fetch("https://api.frankfurter.dev/v2/rate/USD/CNY",as:ReferenceFX.self)
                guard fx.valid, fx.date >= (fresh.fx?.date ?? "") else { throw URLError(.cannotParseResponse) }
                fresh.fx = fx
            } catch { errors.insert("汇率") }
        }
        for kind in [InvestmentKind.gold, .bitcoin] {
            if Task.isCancelled { return }
            do {
                if kind == .bitcoin { try await Task.sleep(for:.seconds(1)) }
                let tick = try await PriceBook.fetch("https://api.gold-api.com/price/" + kind.rawValue,as:MarketTick.self)
                guard tick.valid(for:kind,now:Date()), tick.updatedAt >= (fresh.ticks[kind.rawValue]?.updatedAt ?? .distantPast) else { throw URLError(.cannotParseResponse) }
                fresh.ticks[kind.rawValue] = tick
            } catch { errors.insert(kind.rawValue) }
        }
        guard !Task.isCancelled, let encoded = try? JSONEncoder().encode(fresh) else { return }
        if needsFX && !errors.contains("汇率") { UserDefaults.standard.set(Date(),forKey:"market_fx_checked") }
        UserDefaults.standard.set(encoded,forKey:"market_cache_v1")
        book = fresh
        lastAttempt = Date()
        failed = errors
        warning = errors.isEmpty ? "" : errors.sorted().joined(separator:"、") + " 更新失败，请检查网络后下拉重试。"
    }
}

struct InvestmentLink: View {
    let portfolio: PortfolioRows
    @Binding var showing: Bool
    @ObservedObject var quotes: WalletQuotes
    @AppStorage("fc_hide_amounts") private var hidden = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing:12) {
                Image(systemName:"chart.line.uptrend.xyaxis").font(.title3).foregroundStyle(.teal)
                VStack(alignment:.leading,spacing:3) {
                    Text("理财账户").font(.headline)
                    if hidden || portfolio.rows.isEmpty { Text("黄金 · BTC · 其他持仓").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if !hidden, !portfolio.rows.isEmpty {
                    if let amount = quotes.book.total(portfolio.items) {
                        Text(MoneyFormat.yuan(fromCents:amount)).monospacedDigit()
                    } else { Text("待估值").foregroundStyle(.secondary) }
                }
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.secondary)
            }.padding(.vertical,4).contentShape(Rectangle())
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
    @State private var adding = false
    @State private var removing: LedgerHolding?
    private var portfolio: PortfolioRows { PortfolioRows(scope:model.scope,privateData:data,goals:model.savingsGoals) }
    private var items: [Holding] { portfolio.items }
    private var visibility: String {
        switch model.scope {
        case .family: return "家庭持仓会同步给家人。"
        case .personal: return "个人持仓仅保存在本机。"
        case .all: return "家庭持仓会同步给家人，个人持仓仅保存在本机。"
        }
    }
    private var book: PriceBook { quotes.book }
    private var busy: Bool { quotes.busy }
    private var warning: String { quotes.warning }
    private func stale(_ kind: InvestmentKind) -> Bool { quotes.stale(kind) }
    private func money(_ cents: Int?, signed: Bool = false) -> String {
        guard let cents else { return "待估值" }
        return MoneyFormat.display(cents,hidden:hidden,signed:signed)
    }
    var body: some View {
        List {
            summary
            Section {
                ticker(.gold)
                ticker(.bitcoin)
                if let fx = book.fx {
                    Text("美元兑人民币 \(NSDecimalNumber(decimal:fx.rate).stringValue) · \(fx.date)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !warning.isEmpty { Text(warning).font(.caption).foregroundStyle(.orange) }
                Toggle("账户页每分钟刷新行情",isOn:$auto).tint(.teal)
            } header: { Text("参考行情") } footer: {
                Text("国际金价按金衡盎司换算，不含工费和回收差价。Gold API 美元报价按 Frankfurter 参考汇率折算，汇率非实时。休市或延迟时保留上次价格。")
            }
            Section {
                Button { adding = true } label: { Label("添加持仓",systemImage:"plus.circle.fill") }
                if portfolio.incomplete { Text("部分持仓读取失败，未计入估值。").foregroundStyle(.orange) }
                ForEach(portfolio.rows) { row in position(row) }
                if hidden { Text("显示金额后可编辑已有持仓。").font(.caption).foregroundStyle(.secondary) }
            } header: { Text(model.scope.rawValue + "持仓") } footer: {
                Text(visibility + "估值计入对应账本净资产，不产生收支。请勿在现金账户重复登记。")
            }
        }
        .contentMargins(.bottom,90,for:.scrollContent)
        .ledgerAlert(model)
        .navigationTitle("理财账户")
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button { adding = true } label: { Image(systemName:"plus") }.accessibilityLabel("添加理财持仓")
                Button { hidden.toggle() } label: { Image(systemName:hidden ? "eye.slash" : "eye") }.accessibilityLabel("切换金额可见性")
                Button { Task { await quotes.refresh() } } label: {
                    if busy { ProgressView() } else { Image(systemName:"arrow.clockwise") }
                }.disabled(busy).accessibilityLabel("刷新行情")
            }
        }
        .refreshable { await quotes.refresh() }
        .sheet(isPresented:$adding) { HoldingEditor() }
        .sheet(item:$editing) { entry in HoldingEditor(original:entry) }
        .confirmationDialog(removing?.shared == true ? "从家庭账本移除这笔持仓？家人的持仓列表也会更新。" : "从本机移除这笔持仓？",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { row in
            Button("移除持仓",role:.destructive) {
                do { try model.changePosition(row.item,shared:row.shared,original:row.item,remove:true) }
                catch { model.problem = error.localizedDescription }
            }
        }
    }
    private var summary: some View {
        let total = portfolio.incomplete ? nil : book.total(items)
        let cost = items.reduce(0) { $0 + ($1.cost ?? 0) }
        let delayed = items.contains { $0.kind != .other && stale($0.kind) }
        return Section {
            VStack(alignment:.leading,spacing:9) {
                Text(delayed ? "持仓估值 · 含缓存或延迟报价" : "持仓估值（人民币）").font(.subheadline).foregroundStyle(.secondary)
                Text(items.isEmpty ? "暂无持仓" : money(total)).font(.largeTitle.bold()).monospacedDigit().minimumScaleFactor(0.55).lineLimit(1)
                    .contentTransition(.numericText())
                if !items.isEmpty {
                    LabeledContent("持仓总成本",value:money(cost))
                    if let total {
                        LabeledContent("浮动盈亏",value:money(total-cost,signed:true))
                        if !hidden && cost > 0 {
                            LabeledContent("收益率",value:String(format:"%+.2f%%",Double(total-cost)*100/Double(cost)))
                        }
                    } else { Text("有持仓缺少报价，暂不合计市值和盈亏。").font(.caption) }
                }
            }.padding(.vertical,6)
        }
    }
    private func ticker(_ kind: InvestmentKind) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Image(systemName:kind == .gold ? "square.stack.3d.up.fill" : "bitcoinsign.circle.fill").foregroundStyle(.orange)
                Text(kind.label).font(.headline)
                Spacer()
                if let price = book.price(kind), let cents = MarketMath.cents(price) {
                    Text(MoneyFormat.yuan(fromCents:cents) + "/" + kind.unit).monospacedDigit().fontWeight(.semibold)
                } else { Text("暂无人民币报价").foregroundStyle(.secondary) }
            }
            if let tick = book.ticks[kind.rawValue] {
                Text((stale(kind) ? "缓存或延迟 · " : "报价 · ") + tick.updatedAt.formatted(date:.abbreviated,time:.standard))
                    .font(.caption).foregroundStyle(stale(kind) ? Color.orange : Color.secondary)
                if book.price(kind) == nil {
                    Text("$" + NSDecimalNumber(decimal:tick.price).stringValue + (kind == .gold ? "/金衡盎司" : "/枚")).font(.caption)
                }
            }
        }.padding(.vertical,3)
    }
    private func position(_ row: LedgerHolding) -> some View {
        let item = row.item
        let value = item.value(book)
        return Button { editing = row } label: {
            VStack(spacing:6) {
                HStack {
                    Text(hidden ? item.kind.label : item.title).font(.headline)
                    if model.scope == .all { Text(row.shared ? "家庭" : "我的").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Text(money(value)).monospacedDigit()
                }
                if !hidden {
                    HStack {
                        Text(item.kind.label + " · " + item.units + " " + item.kind.unit)
                        Spacer()
                        if let value, let cost = item.cost { Text(money(value-cost,signed:true)).monospacedDigit() }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical,3)
        }.buttonStyle(.plain).disabled(hidden)
        .swipeActions(allowsFullSwipe:false) {
            if !hidden {
                Button("移除",role:.destructive) { removing = row }
                Button("编辑") { editing = row }.tint(.teal)
            }
        }
    }

}

struct HoldingEditor: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let original: LedgerHolding?
    let onSaved: () -> Void
    @State private var draft: Holding
    @State private var chooseFamily = false
    @State private var failure = ""
    init(original:LedgerHolding? = nil,onSaved:@escaping () -> Void = {}) {
        self.original = original
        self.onSaved = onSaved
        _draft = State(initialValue:original?.item ?? Holding())
    }
    private var shared: Bool {
        original?.shared ?? (model.scope == .family || (model.scope == .all && chooseFamily))
    }
    private var hint: String? {
        if draft.name.count > 30 { return "名称请控制在 30 个字内" }
        if draft.kind == .other && draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return "请输入产品名称" }
        if MarketMath.number(draft.units) == nil { return "请输入大于零的数量，最多 8 位小数" }
        if draft.cost == nil { return "请输入人民币总成本，最多两位小数" }
        if !draft.valid { return "请核对数量和当前单价" }
        return nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if original == nil && model.scope == .all {
                        Picker("账本",selection:$chooseFamily) {
                            Text("家庭").tag(true)
                            Text("我的").tag(false)
                        }.pickerStyle(.segmented)
                    } else {
                        LabeledContent("账本",value:shared ? "家庭" : "我的")
                    }
                } footer: {
                    Text(shared ? "保存后，家人可以查看和修改名称、数量和成本。" : "这笔持仓仅保存在本机。")
                }
                Section {
                    Picker("品种",selection:$draft.kind) {
                        ForEach(InvestmentKind.allCases,id:\.self) { kind in Text(kind.label).tag(kind) }
                    }.pickerStyle(.segmented)
                    TextField(draft.kind == .other ? "产品名称（必填）" : "账户名称（选填）",text:$draft.name)
                    field("数量（\(draft.kind.unit)）",$draft.units)
                    field("总成本（元）",$draft.basis)
                    if draft.kind == .other { field("当前单价（元）",$draft.manual) }
                } footer: {
                    if let hint { Text(hint) }
                    else { Text("保存后计入净资产，不会从现金账户自动扣款。") }
                }
                if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
            }.navigationTitle(original == nil ? "添加理财持仓" : "编辑理财持仓").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        draft.name = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
                        do {
                            try model.changePosition(draft,shared:shared,original:original?.item)
                            onSaved()
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }.disabled(hint != nil)
                }
            }
        }
    }
    private func field(_ label:String,_ input:Binding<String>) -> some View {
        HStack { Text(label); Spacer(); TextField("0",text:input).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
    }
}
