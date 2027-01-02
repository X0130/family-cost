import SwiftUI

struct VoiceCorrection: Identifiable {
    let id = UUID()
    let rows: [TransactionRecord]
    let amount: Int
}

struct CorrectionReview: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    let request: VoiceCorrection
    let saved: () -> Void
    @State private var choice: TransactionRecord?
    @State private var error = ""
    var body: some View {
        NavigationStack {
            List {
                if hidden { Text("显示金额后再试") }
                else {
                    Section("选择原账单 · 按最近更新排序") {
                        ForEach(request.rows) { row in
                            Button { choice = row } label: {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(row.merchant.isEmpty ? BillCategory.find(row.categoryId).name : row.merchant)
                                    Text([row.isFamilyBill ? "家庭" : "我的",row.type.displayName,row.occurredDate.formatted(),row.paymentLabel].joined(separator:" · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(row.amountLabel(hidden:false) + " → " + MoneyFormat.yuan(fromCents:request.amount))
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("核对金额").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .alert("确认修改这笔账单？",isPresented:Binding(get:{ choice != nil && !hidden },set:{ if !$0 { choice = nil } }),presenting:choice) { row in
                Button("确认修改") {
                    var updated = row
                    updated.amountCents = request.amount
                    if model.saveEdit(original:row,draft:updated,remember:false) { saved() }
                    else { error = model.problem ?? "未能修改，请重新核对" }
                }
                Button("取消",role:.cancel) {}
            } message: { row in
                Text("\(row.merchant) · \(row.occurredDate.formatted())\n\(row.amountLabel(hidden:false)) → \(MoneyFormat.yuan(fromCents:request.amount))" + (row.isFamilyBill ? "\n修改将同步给家人" : ""))
            }
        }
    }
}

struct BillPager: View {
    @State private var rows: [TransactionRecord]
    @State private var index: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    init(_ row:TransactionRecord, in source:[TransactionRecord]) {
        let position = source.firstIndex { $0.id == row.id }
        _rows = State(initialValue:position == nil ? [row] : source)
        _index = State(initialValue:position ?? 0)
    }
    private func turn(_ step:Int) {
        guard rows.indices.contains(index + step) else { return }
        withAnimation(reduced ? nil : .snappy(duration:0.24)) { index += step }
    }
    var body: some View {
        TransactionDetail(tx:rows[index]).id(rows[index].id)
            .transition(.opacity)
            .simultaneousGesture(DragGesture(minimumDistance:30).onEnded { value in
                let d = value.translation
                if abs(d.width) > max(72,abs(d.height)*2) { turn(d.width < 0 ? 1 : -1) }
            })
            .safeAreaInset(edge:.bottom,spacing:0) {
                if rows.count > 1 {
                    HStack(spacing:18) {
                        Button { turn(-1) } label: { Image(systemName:"chevron.left").frame(width:44,height:44) }
                            .disabled(index == 0).accessibilityLabel("上一笔")
                        Text("\(index+1) / \(rows.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button { turn(1) } label: { Image(systemName:"chevron.right").frame(width:44,height:44) }
                            .disabled(index+1 == rows.count).accessibilityLabel("下一笔")
                    }.background(.regularMaterial,in:Capsule())
                }
            }.sensoryFeedback(.selection,trigger:index)
            .presentationCornerRadius(26)
    }
}

// Group display values only. Editable amounts and export values keep their raw format.
extension MoneyFormat {
    static func ledgerAmount(_ cents: Int, hidden: Bool = false) -> String {
        guard !hidden else { return "¥****" }
        let value = Decimal(cents.magnitude) / 100
        let digits = value.formatted(.number.locale(Locale(identifier:"zh_CN")).precision(.fractionLength(2)))
        return (cents < 0 ? "-¥" : "¥") + digits
    }
}

struct PeekMoney: View {
    let cents: Int
    let hidden: Bool
    @GestureState private var reveal = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Text(MoneyFormat.ledgerAmount(cents, hidden:hidden && !reveal))
            .contentTransition(reduced || hidden ? .identity : .numericText(value:Double(cents)))
            .animation(reduced || hidden ? nil : .snappy(duration:0.3),value:cents)
            .simultaneousGesture(LongPressGesture(minimumDuration:0.35).sequenced(before:DragGesture(minimumDistance:0))
                .updating($reveal) { stage,state,_ in if case .second(true,_) = stage { state = true } })
            .accessibilityHint(hidden ? "按住查看，松开隐藏" : "")
    }
}
