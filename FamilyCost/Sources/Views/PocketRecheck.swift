import SwiftUI

extension TransactionRecord {
    func pocketDirection(_ cards:[Account]) -> Bool? {
        if let pocketIncoming { return pocketIncoming }
        if type != .transfer { return type == .income }
        let from = cards.contains { $0.id == accountId && $0.isAlipayPocket }
        let to = cards.contains { $0.id == targetAccountId && $0.isAlipayPocket }
        return from == to ? nil : to
    }

    var canRecheckPocket:Bool {
        isFamilyBill && id.hasPrefix(PocketWire.billPrefix) && pocketCheckedAt != nil &&
        includedInReceipt && !needsReview && refundOf == nil && type != .refund
    }
}

// Correct the existing family bill. Never publish a second pending notice.
struct PocketRecheck:View {
    @EnvironmentObject private var model:AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    let original:TransactionRecord
    @State private var members = [String:String]()
    @State private var payer = ""
    @State private var pocket = ""
    @State private var counter = ""
    @State private var transfer = false
    @State private var category = ""
    @State private var issue:String?
    private var accounts:[Account] { model.sharedAccounts.map(\.account) }
    private var incoming:Bool { original.pocketDirection(accounts) == true }
    private var kind:TransactionType { incoming ? .income : .expense }
    private var ready:Bool {
        members[payer] != nil && accounts.contains { $0.id == pocket && $0.isAlipayPocket } &&
        (!transfer || (counter != pocket && accounts.contains { $0.id == counter }))
    }

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("通知金额",value:MoneyFormat.display(original.amountCents,hidden:hidden))
                    Picker("成员",selection:$payer) {
                        ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                    }
                    Picker("家庭小荷包",selection:$pocket) {
                        Text("请选择").tag("")
                        ForEach(accounts.filter(\.isAlipayPocket)) { Text($0.name).tag($0.id) }
                    }
                }
                Section {
                    Picker("用途",selection:$transfer) {
                        Text(kind.displayName).tag(false)
                        Text("账户转账").tag(true)
                    }.pickerStyle(.segmented)
                    if transfer {
                        Picker(incoming ? "转出账户" : "转入账户",selection:$counter) {
                            Text("请选择").tag("")
                            ForEach(accounts.filter { $0.id != pocket }) { Text($0.name).tag($0.id) }
                        }
                    } else {
                        CategoryButton(kind:kind,value:category) { category = $0 }
                    }
                } footer: {
                    Text("保存后更新家庭账本中的原单，取消则保留原记录。")
                }
            }
            .navigationTitle("重新核对").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        do {
                            try model.recheckPocket(original,payer:payer,pocket:pocket,
                                                    counter:transfer ? counter : nil,category:category)
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }.disabled(!ready || hidden)
                }
            }
            .task {
                do {
                    guard original.pocketDirection(accounts) != nil else {
                        throw LedgerError("旧转账的方向不明确，请从账单详情编辑。")
                    }
                    members = try DatabaseManager.shared.receiptMembers()
                    payer = original.paidByMemberId
                    transfer = original.type == .transfer
                    pocket = (transfer && incoming ? original.targetAccountId : original.accountId) ?? ""
                    if transfer { counter = (incoming ? original.accountId : original.targetAccountId) ?? "" }
                    category = transfer ? (incoming ? "other_income" : BillCategory.livingExpense.id) : original.categoryId
                } catch { issue = error.localizedDescription }
            }
            .alert("暂时无法重新核对",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
                Button("好") {}
            } message: { Text(issue ?? "") }
        }
    }
}
