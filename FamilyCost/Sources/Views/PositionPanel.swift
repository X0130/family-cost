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
    private var item:Holding { row.item }
    private var next:String? { MarketMath.adjusted(item.units,delta:delta,adding:adding) }
    private var revised:Holding? {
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
                    LabeledContent(row.shared ? "家庭持仓" : "我的持仓",value:item.units + " " + item.kind.unit)
                    if let amount = item.value(quotes.book) {
                        LabeledContent("当前市值",value:MoneyFormat.yuan(fromCents:amount))
                    }
                    Picker("操作",selection:$adding) {
                        Text("增持").tag(true)
                        Text("减持").tag(false)
                    }.pickerStyle(.segmented)
                    HStack {
                        Text(adding ? "增加数量" : "减少数量")
                        TextField("0",text:$delta).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                        Text(item.kind.unit).foregroundStyle(.secondary)
                    }
                    if item.kind == .other {
                        TextField("调整后剩余持仓的总成本（元）",text:$newCost).keyboardType(.decimalPad)
                    }
                    if let next {
                        LabeledContent("调整后",value:next + " " + item.kind.unit).foregroundStyle(.tint)
                    } else if !delta.isEmpty {
                        Text(adding ? "数量须大于零，最多 8 位小数。" : "请填写小于持仓的正数。清仓请左滑持仓并选择移除。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text((row.shared ? "家庭成员可见。" : "仅保存在本机。") + "只调整估值，不自动扣款或记入收支。")
                }
                Section("收益走势 · 估算") { ReturnChart(history:quotes.yields[row.markKey] ?? YieldHistory()) }
                Section { DisclosureGroup("人民币单价 · 本机采样") { trend } }
                Section {
                    ForEach(Array((item.movements ?? []).enumerated()),id:\.offset) { _,event in
                        VStack(alignment:.leading,spacing:4) {
                            let buying = (Decimal(string:event.after) ?? 0) > (Decimal(string:event.before) ?? 0)
                            let action = buying ? "增持 " : "减持 "
                            let prefix = event.before.isEmpty ? "初始持仓 " : action + event.before + " → "
                            Text(prefix + event.after + " " + event.kind.unit)
                                .font(.body.monospacedDigit())
                            Text(Date(timeIntervalSince1970:TimeInterval(event.time)).formatted(date:.abbreviated,time:.shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if (item.movements ?? []).isEmpty { Text("此后调整的数量会记录在这里。").foregroundStyle(.secondary) }
                } header: { Text("数量变动 · 最近 24 次") }
            }
            .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(adding ? "确认增持" : "确认减持") {
                        guard let revised, !saving else { return }
                        saving = true
                        do {
                            try model.changePosition(revised,shared:row.shared,original:item)
                            dismiss()
                        } catch { self.error = error.localizedDescription; saving = false }
                    }.disabled(revised == nil || saving)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder private var trend:some View {
        let samples = points
        Picker("价格区间",selection:$days) {
            Text("近 7 天").tag(7)
            Text("近 30 天").tag(30)
        }.pickerStyle(.segmented)
        if let first = samples.first, let last = samples.last, samples.count > 1, first.price > 0 {
            let rate = NSDecimalNumber(decimal:(last.price-first.price)/first.price).doubleValue * 100
            LabeledContent(first.date.formatted(.dateTime.month().day()) + " – " + last.date.formatted(.dateTime.month().day()),
                           value:String(format:"%+.2f%%",rate))
            Chart(samples,id:\.date) { point in
                let value = NSDecimalNumber(decimal:point.price).doubleValue
                LineMark(x:.value("日期",point.date),y:.value("单价",value))
                PointMark(x:.value("日期",point.date),y:.value("单价",value))
            }.chartYScale(domain:.automatic(includesZero:false)).frame(height:132)
            Text("有报价的 \(samples.count) 天，每天保留最后一次记录。涨跌幅按图中首末两个采样点计算。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("至少需要两天的记录。打开账户页后会逐日积累，缺失的报价不会补填。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
