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
    @Binding var showing: Bool
    @ObservedObject var quotes: WalletQuotes
    @AppStorage("fc15_holdings") private var data = Data()
    @AppStorage("fc_hide_amounts") private var hidden = false
    var body: some View {
        NavigationLink { InvestmentPage(quotes:quotes).onAppear { showing = true }.onDisappear { showing = false } } label: {
            HStack(spacing:12) {
                Image(systemName:"chart.line.uptrend.xyaxis").font(.title3).foregroundStyle(.teal)
                VStack(alignment:.leading,spacing:3) {
                    Text("理财账户").font(.headline)
                    if hidden || data.isEmpty { Text("黄金 · BTC · 其他持仓").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if !hidden, let items = try? JSONDecoder().decode([Holding].self,from:data), !items.isEmpty {
                    if let amount = quotes.book.total(items) {
                        Text(MoneyFormat.yuan(fromCents:amount)).monospacedDigit()
                    } else { Text("待估值").foregroundStyle(.secondary) }
                }
            }.padding(.vertical,4)
        }
    }
}

struct InvestmentPage: View {
    @ObservedObject var quotes: WalletQuotes
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc15_holdings") private var data = Data()
    @AppStorage("fc15_market_auto") private var auto = true
    @State private var editing: Holding?
    @State private var removing: Holding?
    private var decoded: [Holding]? {
        data.isEmpty ? [] : (try? JSONDecoder().decode([Holding].self,from:data))
    }
    private var items: [Holding] { decoded ?? [] }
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
                if decoded == nil {
                    Text("本机持仓读取失败，已停止写入以保护原数据。").foregroundStyle(.orange)
                } else {
                    ForEach(items) { item in position(item) }
                    Button { editing = Holding() } label: { Label("添加持仓",systemImage:"plus.circle.fill") }
                        .disabled(hidden)
                    if hidden { Text("点右上角眼睛显示金额后可修改持仓").font(.caption).foregroundStyle(.secondary) }
                }
            } header: { Text("我的持仓") } footer: {
                Text("只保存在本机，包含在本机设置快照内。估值计入个人净资产，不计入收支或家庭账本。请勿在现金账户重复登记同一笔资产。")
            }
        }
        .navigationTitle("理财账户")
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button { hidden.toggle() } label: { Image(systemName:hidden ? "eye.slash" : "eye") }.accessibilityLabel("切换金额可见性")
                Button { Task { await quotes.refresh() } } label: {
                    if busy { ProgressView() } else { Image(systemName:"arrow.clockwise") }
                }.disabled(busy).accessibilityLabel("刷新行情")
            }
        }
        .refreshable { await quotes.refresh() }
        .sheet(item:$editing) { item in
            HoldingEditor(draft:item) { changed in
                guard var next = decoded else { return false }
                if let i = next.firstIndex(where:{ $0.id == changed.id }) { next[i] = changed }
                else { next.append(changed) }
                return persist(next)
            }
        }
        .confirmationDialog("从本机移除这笔持仓？不会产生卖出记录。",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { item in
            Button("移除持仓",role:.destructive) { _ = persist(items.filter { $0.id != item.id }) }
        }
    }
    private func persist(_ next:[Holding]) -> Bool {
        guard decoded != nil, let encoded = try? JSONEncoder().encode(next) else { return false }
        data = encoded
        return true
    }
    private var summary: some View {
        let total = book.total(items)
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
    private func position(_ item: Holding) -> some View {
        let value = item.value(book)
        return Button { editing = item } label: {
            VStack(spacing:6) {
                HStack { Text(item.title).font(.headline); Spacer(); Text(money(value)).monospacedDigit() }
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
                Button("移除",role:.destructive) { removing = item }
                Button("编辑") { editing = item }.tint(.teal)
            }
        }
    }

}

private struct HoldingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: Holding
    let save: (Holding) -> Bool
    @State private var error = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("品种",selection:$draft.kind) {
                        ForEach(InvestmentKind.allCases,id:\.self) { kind in Text(kind.label).tag(kind) }
                    }.pickerStyle(.segmented)
                    TextField(draft.kind == .other ? "产品名称（必填）" : "账户名称（选填）",text:$draft.name)
                    field("数量（\(draft.kind.unit)）",$draft.units)
                    field("总成本（元）",$draft.basis)
                    if draft.kind == .other { field("当前单价（元）",$draft.manual) }
                } footer: {
                    Text("请输入全部持仓的人民币总成本，最多两位小数。数量最多八位小数。增减持仓后请同步修改数量和总成本。")
                }
                if error { Text("保存失败，请重新打开后再试。").foregroundStyle(.orange) }
            }.navigationTitle("理财持仓").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        draft.name = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
                        guard draft.valid, save(draft) else { error = true; return }
                        dismiss()
                    }.disabled(!draft.valid)
                }
            }
        }
    }
    private func field(_ label:String,_ input:Binding<String>) -> some View {
        HStack { Text(label); Spacer(); TextField("0",text:input).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
    }
}
