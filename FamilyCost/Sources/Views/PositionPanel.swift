import SwiftUI
import Charts

struct PositionPanel: View {
    let row: LedgerHolding
    @ObservedObject var quotes: WalletQuotes
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var adding = true
    @State private var delta = ""
    @State private var newCost = ""
    @State private var days = 7
    @State private var saving = false
    @State private var error = ""
    @AppStorage("portfolio.display.usd") private var usd = false
    @State private var shared: Bool
    @State private var confirmMove = false
    init(row:LedgerHolding,quotes:WalletQuotes) {
        self.row = row
        self.quotes = quotes
        _shared = State(initialValue:row.shared)
    }
    private var moving:Bool { shared != row.shared }
    private var currency:PortfolioCurrency { PortfolioCurrency(usd:usd,book:quotes.book) }
    private var item:Holding { row.item }
    private var next:String? { MarketMath.adjusted(item.units,delta:delta,adding:adding) }
    private var revised:Holding? {
        if moving && delta.isEmpty && newCost.isEmpty { return item }
        guard let next else { return nil }
        var copy = item
        copy.units = next
        if item.kind == .other { copy.basis = newCost }
        return copy.valid ? copy : nil
    }
    private var points:[PricePoint] {
        PricePoint.recent(quotes.samples[row.markKey] ?? [],days:days)
    }

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment:.leading,spacing:6) {
                        Text("当前市值 · " + currency.code).font(.subheadline).foregroundStyle(.secondary)
                        if let amount = currency.value(item) {
                            Text(currency.display(amount)).font(.system(.title,design:.rounded,weight:.semibold).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.55)
                        } else {
                            Text("待估值").font(.title3.weight(.medium))
                        }
                        Text(quotes.timestamp(row,usd:usd)).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical,4)
                    LabeledContent("持仓数量",value:item.units + " " + item.kind.unit).monospacedDigit()
                    PositionOwner(shared:$shared)
                } footer: {
                    Text((shared ? "家庭成员可见。" : "仅保存在本机。") + (moving ? "仅转移持仓时，数量可留空。" : ""))
                }
                Section {
                    Picker("操作",selection:$adding) {
                        Text("增持").tag(true)
                        Text("减持").tag(false)
                    }.pickerStyle(.segmented)
                    WalletField(title:(adding ? "增持数量" : "减持数量") + "（" + item.kind.unit + "）",text:$delta,prompt:"0")
                    if item.kind == .other {
                        WalletField(title:"调整后持仓总成本（元）",text:$newCost)
                    }
                    if let next {
                        LabeledContent("调整后持仓") {
                            Text(next + " " + item.kind.unit).font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(.primary)
                        }
                    } else if !delta.isEmpty {
                        Text(adding ? "数量须大于零，最多 8 位小数。" : "请填写小于持仓的正数。清仓请左滑持仓并选择移除。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if !error.isEmpty { Label(error,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
                }
                Section("收益走势（估算）") { ReturnChart(history:quotes.yields[row.markKey] ?? YieldHistory(),currency:currency) }
                Section { DisclosureGroup("单价走势 · " + currency.code + "/" + item.kind.unit) { trend } }
                Section {
                    ForEach(Array((item.movements ?? []).enumerated()),id:\.offset) { _,event in
                        let buying = (Decimal(string:event.after) ?? 0) > (Decimal(string:event.before) ?? 0)
                        let action = event.before.isEmpty ? "初始持仓" : (buying ? "增持" : "减持")
                        let prefix = event.before.isEmpty ? "" : event.before + " → "
                        LabeledContent {
                            Text(prefix + event.after + " " + event.kind.unit)
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.primary)
                                .multilineTextAlignment(.trailing)
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Text(action)
                                Text(Date(timeIntervalSince1970:TimeInterval(event.time)).formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityElement(children:.combine)
                    }
                    if (item.movements ?? []).isEmpty { Text("暂无变动").foregroundStyle(.secondary) }
                } header: { Text((item.movements?.count ?? 0) >= 24 ? "数量变动 · 最近 24 次" : "数量变动") }
            }
            .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(moving ? "保存" : adding ? "确认增持" : "确认减持") {
                        if moving { confirmMove = true } else { save() }
                    }.disabled(revised == nil || saving)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .confirmPositionMove($confirmMove,shared:shared,save:save)
        }
    }

    private func save() {
        guard let revised, !saving else { return }
        saving = true
        do {
            if moving {
                let moved = try model.movePosition(revised,from:row)
                quotes.didMove(row,to:moved)
            } else { try model.changePosition(revised,shared:row.shared,original:item) }
            dismiss()
        } catch { self.error = error.localizedDescription; saving = false }
    }

    @ViewBuilder private var trend:some View {
        let samples = points
        Picker("价格区间",selection:$days) {
            Text("近 7 天").tag(7)
            Text("近 30 天").tag(30)
        }.pickerStyle(.segmented)
        if usd && quotes.book.fx?.valid != true {
            Text("缺少换算汇率").foregroundStyle(.secondary)
        } else if let first = samples.first, let last = samples.last, samples.count > 1, first.price > 0 {
            let rate = NSDecimalNumber(decimal:(last.price-first.price)/first.price).doubleValue * 100
            let accent = LedgerPalette.market(rate)
            LabeledContent(first.date.formatted(.dateTime.month().day()) + " – " + last.date.formatted(.dateTime.month().day())) {
                Text(String(format:"%+.2f%%",rate)).foregroundStyle(accent)
            }
            Chart(samples,id:\.date) { point in
                let value = NSDecimalNumber(decimal:currency.fromYuan(point.price) ?? point.price).doubleValue
                LineMark(x:.value("日期",point.date),y:.value("单价",value)).foregroundStyle(accent)
                PointMark(x:.value("日期",point.date),y:.value("单价",value)).foregroundStyle(accent)
            }.chartYScale(domain:.automatic(includesZero:false)).frame(height:132)
            Text("取本机每日最后一次报价，涨跌幅按首末两次报价计算。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("打开账户页记录报价，满两天后显示走势。缺失日期不补算。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
