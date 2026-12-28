import SwiftUI

extension View {
    @MainActor
    func billSwipeActions(_ tx: TransactionRecord, editing: Binding<TransactionRecord?>,
                          model: AppViewModel) -> some View {
        // The first trailing action is the outermost button. A long swipe must never delete.
        swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", role: .destructive) { model.deleteTransaction(tx) }
                .tint(.red)
            Button("编辑") { editing.wrappedValue = tx }
                .tint(.blue)
        }
    }
}

struct TransactionDetail: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var current: TransactionRecord
    @State private var comment = ""
    @State private var action: Action?
    @State private var deleting = false

    private func move(family: Bool) {
        guard current.isFamilyBill != family else { return }
        var next = current
        next.ledgerId = family ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID
        apply(next)
    }

    private func apply(_ next: TransactionRecord) {
        guard model.saveEdit(original: current, draft: next, remember: false) else { return }
        do {
            if let saved = try DatabaseManager.shared.transaction(id: current.id) { current = saved }
            else { dismiss() }
        } catch { model.problem = error.localizedDescription }
    }

    private enum Action: String, Identifiable {
        case edit, repeatBill, refund
        var id: String { rawValue }
    }

    init(tx: TransactionRecord) {
        _current = State(initialValue: tx)
    }

    var body: some View {
        NavigationStack {
            List {
                VStack(spacing: 8) {
                    Image(systemName: BillCategory.find(current.categoryId).symbol)
                        .font(.title2).foregroundStyle(.tint)
                        .frame(width: 54, height: 54)
                        .background(Color.accentColor.opacity(0.12), in: Circle())
                    Text(current.merchant).font(.title3.weight(.medium))
                    Text(current.amountLabel(hidden: hidden))
                        .font(.largeTitle.bold().monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1)
                    Text(current.occurredDate.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .listRowBackground(Color.clear)

                Section {
                    if current.type == .transfer || current.refundOf != nil {
                        LabeledContent("分类", value: current.type == .transfer ? "账户互转" : BillCategory.find(current.categoryId).name + " · 跟随原单")
                    } else {
                        CategoryButton(kind: current.type, value: current.categoryId, recent: hidden ? [] : model.transactions) { key in
                            guard key != current.categoryId else { return }
                            var next = current
                            next.categoryId = key
                            apply(next)
                        }
                    }
                    if current.refundOf == nil {
                        Menu {
                            Button {
                                move(family: true)
                            } label: {
                                Label(current.isFamilyBill ? "家庭" : "家庭 · 共享商户、金额、分类、备注和标签", systemImage: current.isFamilyBill ? "checkmark" : "house")
                            }.disabled(current.isFamilyBill)
                            Button {
                                move(family: false)
                            } label: {
                                Label(current.isFamilyBill ? "我的 · 从家庭账本移除" : "我的", systemImage: current.isFamilyBill ? "person" : "checkmark")
                            }.disabled(!current.isFamilyBill)
                        } label: {
                            HStack {
                                Text("账本").foregroundStyle(Color.primary)
                                Spacer()
                                Label(current.isFamilyBill ? "家庭" : "我的", systemImage: current.isFamilyBill ? "house.fill" : "person.fill")
                                Image(systemName:"chevron.up.chevron.down").font(.caption)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                    } else { LabeledContent("账本",value:(current.isFamilyBill ? "家庭" : "我的") + " · 跟随原单") }
                    LabeledContent("付款人", value: current.paidByName)
                    LabeledContent(current.type == .transfer ? "转出账户" : "支付方式", value: current.paymentLabel)
                    if current.type == .transfer {
                        let target = model.accountSummaries.first { $0.id == current.targetAccountId }
                        LabeledContent("转入账户", value: target?.account.name ?? "未显示")
                    }
                    if current.feeCents > 0 {
                        LabeledContent("手续费", value: MoneyFormat.display(current.feeCents, hidden: hidden))
                    }
                    if !current.eventTag.isEmpty { LabeledContent("专项", value: current.eventTag) }
                    if !current.note.isEmpty { Text(current.note) }
                }
                if !hidden { BillMedia(tx: current) }
                if current.isFamilyBill {
                    Section("家庭留言") {
                        if !current.partnerAckBy.isEmpty {
                            Label("\(current.partnerAckBy) 已阅", systemImage: "checkmark.circle")
                            if !current.partnerComment.isEmpty { Text(current.partnerComment) }
                        }
                        HStack {
                            TextField("添加留言（可选）", text: $comment)
                            Button("标为已阅") {
                                model.acknowledgeTransaction(current, comment: comment)
                                if model.problem == nil { comment = "" }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                Section {
                    Button { action = .repeatBill } label: { Label("再记一笔", systemImage: "plus.square.on.square") }
                    if current.type == .expense {
                        Button { action = .refund } label: { Label("关联退款", systemImage: "arrow.uturn.backward") }
                    }
                    NavigationLink { ChangeLog(id: current.id) } label: { Label("修改记录", systemImage: "clock.arrow.circlepath") }
                    Button("删除账单", role: .destructive) { deleting = true }
                }
            }
            .sensoryFeedback(.success, trigger: current.categoryId)
            .sensoryFeedback(.selection, trigger: current.ledgerId)
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("编辑") { action = .edit } }
            }
            .confirmationDialog("删除这笔账单？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    model.deleteTransaction(current)
                    if model.problem == nil { dismiss() }
                }
            }
            .ledgerAlert(model)
            .sheet(item: $action) { item in
                if item == .edit {
                    EditTransactionSheet(tx: current)
                } else {
                    QuickAddTransactionSheet(initialScope: current.isFamilyBill ? .family : .personal,
                                              template: current, linkingRefund: item == .refund,
                                              onSaved: { })
                }
            }
            .onChange(of: model.dataRevision, initial: true) { _, _ in
                do {
                    guard let latest = try DatabaseManager.shared.transaction(id: current.id) else {
                        dismiss()
                        return
                    }
                    current = latest
                } catch { model.problem = error.localizedDescription }
            }
        }
    }
}

struct EditTransactionSheet: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    private let original: TransactionRecord
    @State private var draft: TransactionRecord
    @State private var remember = false
    @State private var confirmSharing = false
    @State private var amountInput = ""
    @State private var feeInput = ""
    @AppStorage("fc_hide_amounts") private var hidden = false

    private func accountPicker(_ title: String, _ binding: Binding<String?>) -> some View {
        Picker(title, selection: binding) {
            Text("未关联账户").tag(String?.none)
            if let id = binding.wrappedValue, !model.accountSummaries.contains(where: { $0.id == id }) {
                Text("原账户（不可用）").tag(Optional(id))
            }
            ForEach(model.accountSummaries) { item in
                Text(item.account.name).tag(Optional(item.id))
            }
        }
    }

    init(tx: TransactionRecord) {
        original = tx
        _draft = State(initialValue: tx)
    }

    private var shouldLearn: Bool {
        draft.type == .expense && !RemoteAIClassifier.isGenericMerchant(draft.merchant)
            && (draft.ledgerId != original.ledgerId || draft.categoryId != original.categoryId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("金额") {
                        TextField(hidden ? "留空保留原金额" : MoneyFormat.yuan(fromCents: original.amountCents), text: $amountInput)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    DatePicker("交易时间", selection: Binding(get: { draft.occurredDate }, set: {
                        draft.occurredAt = Int64($0.timeIntervalSince1970)
                    }), in: ...max(Date(), original.occurredDate))
                    if original.paidByMemberId == DatabaseManager.shared.currentMemberId {
                        accountPicker(draft.type == .transfer ? "转出账户" : "付款账户", $draft.accountId)
                        if draft.type == .transfer { accountPicker("转入账户", $draft.targetAccountId) }
                    } else {
                        LabeledContent("支付方式", value: original.paymentLabel)
                    }
                    if draft.type == .transfer {
                        LabeledContent("手续费") {
                            TextField(hidden ? "留空保留原值" : MoneyFormat.yuan(fromCents: original.feeCents), text: $feeInput)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section {
                    TextField("商户", text: $draft.merchant)
                    if draft.refundOf == nil && draft.type != .transfer {
                        CategoryButton(kind: draft.type, value: draft.categoryId) { draft.categoryId = $0 }
                    }
                    Picker("账本", selection: $draft.ledgerId) {
                        Text("家庭").tag(DatabaseManager.familyLedgerID)
                        Text("个人").tag(DatabaseManager.personalLedgerID)
                    }
                    .disabled(draft.refundOf != nil)
                    Picker("专项标签", selection: $draft.eventTag) {
                        Text("无").tag("")
                        if !draft.eventTag.isEmpty && !BillCategory.presetEventTags.contains(draft.eventTag) {
                            Text(draft.eventTag).tag(draft.eventTag)
                        }
                        ForEach(BillCategory.presetEventTags, id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("备注") {
                    TextField("添加备注", text: $draft.note, axis: .vertical).lineLimit(2...6)
                }
                if shouldLearn {
                    Section {
                        Toggle("记住这个商户的分类和账本", isOn: $remember)
                    } footer: {
                        Text("以后自动识别到这个商户时，优先使用这里的分类和账本。")
                    }
                }
            }
            .navigationTitle("编辑账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if draft.isFamilyBill && !original.isFamilyBill { confirmSharing = true }
                        else { save() }
                    }
                }
            }
            .confirmationDialog("家庭成员将看到商户、金额、备注和标签。私密卡信息仅自己可见。",
                                isPresented: $confirmSharing, titleVisibility: .visible) {
                Button("共享到家庭账本") { save() }
            }
            .ledgerAlert(model)
        }
    }

    private func save() {
        var edited = draft
        if !amountInput.isEmpty {
            guard let cents = MoneyFormat.parse(amountInput.replacingOccurrences(of: ",", with: ".")), cents > 0 else {
                model.problem = "请填写有效金额，最多两位小数"
                return
            }
            edited.amountCents = cents
        }
        if !feeInput.isEmpty {
            guard let fee = MoneyFormat.parse(feeInput.replacingOccurrences(of: ",", with: ".")) else {
                model.problem = "请填写有效手续费"
                return
            }
            edited.feeCents = fee
        }
        if edited == original || model.saveEdit(original: original, draft: edited, remember: remember && shouldLearn) {
            dismiss()
        }
    }
}

struct BillList: View {
    @EnvironmentObject private var model: AppViewModel
    let title: String
    let records: [TransactionRecord]
    @State private var detail: TransactionRecord?
    @State private var editing: TransactionRecord?

    var body: some View {
        List(records) { tx in
            Button { detail = tx } label: {
                VStack(alignment: .leading) {
                    TransactionRow(tx: tx)
                    Text(tx.occurredDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .billSwipeActions(tx, editing: $editing, model: model)
        }
        .overlay {
            if records.isEmpty {
                ContentUnavailableView("暂无符合条件的账单", systemImage: "receipt")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detail) { TransactionDetail(tx: $0) }
        .sheet(item: $editing) { EditTransactionSheet(tx: $0) }
    }
}
