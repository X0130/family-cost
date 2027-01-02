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
                .tint(.gray)
        }
    }
}

extension EnvironmentValues {
    // Only chart drill-downs emphasize the fee; the editable transfer stays intact.
    @Entry var cashFlowBreakdown: Bool = false
}

struct TransactionDetail: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.cashFlowBreakdown) private var cashFlowBreakdown
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @GestureState private var previewAmount = false
    @State private var current: TransactionRecord
    @State private var comment = ""
    @State private var action: Action?
    @State private var recheck:TransactionRecord?
    @State private var deleting = false

    private func move(family: Bool) {
        guard current.isFamilyBill != family else { return }
        var next = current
        next.ledgerId = family ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID
        apply(next)
    }

    @State private var noteDraft = ""
    @State private var editingNote = false
    @AppStorage("fc15_learn") private var learn = true
    @discardableResult private func apply(_ next: TransactionRecord) -> Bool {
        let remember = learn && current.type == .expense && current.paidByMemberId == DatabaseManager.shared.currentMemberId && current.categoryId != next.categoryId && !current.merchant.isEmpty && !BillCategory.all.contains(where:{ $0.name == current.merchant })
        guard model.saveEdit(original: current, draft: next, remember: remember) else { return false }
        do {
            if let saved = try DatabaseManager.shared.transaction(id: current.id) { current = saved }
            else { dismiss() }
        } catch { model.problem = error.localizedDescription; return false }
        return true
    }

    private func quickAccount(_ target: Bool) -> some View {
        let id = target ? current.targetAccountId : current.accountId
        let title = target ? "转入账户" : current.type == .transfer ? "转出账户" : "付款账户"
        let display = model.visibleAccounts.first { $0.id == id }?.account.name ?? (id != nil ? "原账户" : (target ? "未显示" : current.paymentLabel))
        return Menu {
            if current.type != .transfer { Button("不关联账户") { var next = current; next.accountId = nil; apply(next) } }
            ForEach(model.visibleAccounts) { entry in
                Button(entry.account.name) {
                    var next = current
                    if target { next.targetAccountId = entry.id } else { next.accountId = entry.id }
                    apply(next)
                }.disabled(entry.id == id || (current.type == .transfer && entry.id == (target ? current.accountId : current.targetAccountId)))
            }
        } label: { menuRow(title, value: display) }.buttonStyle(.borderless)
    }

    private func menuRow(_ title: String, value: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(value).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    private var showsFee: Bool {
        cashFlowBreakdown && current.type == .transfer && current.feeCents > 0
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(current.merchant.isEmpty ? current.type.displayName : current.merchant)
                .font(.headline).foregroundStyle(.secondary)
            if showsFee {
                Text("手续费支出 " + MoneyFormat.ledgerAmount(current.feeCents, hidden: hidden))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(hidden ? Color.primary : LedgerPalette.outflow)
            }
            Button { action = .amount } label: {
                HStack(spacing: 10) {
                    if showsFee { Text("转账金额").font(.subheadline).foregroundStyle(.secondary) }
                    Text(current.amountLabel(hidden: hidden && !previewAmount))
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.35)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .updating($previewAmount) { phase, value, _ in
                                if case .second(true, _) = phase { value = true }
                            })
                        .font(.system(showsFee ? .body : .largeTitle, design: .rounded, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Image(systemName: "pencil").font(.body).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("修改" + current.type.displayName + "金额")
            .accessibilityValue(current.amountLabel(hidden: hidden && !previewAmount))
            .accessibilityHint(hidden ? "按住查看，松开隐藏" : "")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private enum Action: String, Identifiable {
        case edit, repeatBill, refund, amount
        var id: String { rawValue }
    }

    init(tx: TransactionRecord) {
        _current = State(initialValue: tx)
    }

    @State private var commenting = false
    @State private var historyOpen = false
    @AppStorage("fc_alert_amount") private var threshold = 1000
    private var needsAck: Bool {
        current.type == .expense && current.amountCents >= threshold*100 && current.partnerAckBy.isEmpty &&
        current.paidByMemberId != DatabaseManager.shared.currentMemberId
    }

    var body: some View {
        NavigationStack {
            List {
                summary
                Section {
                    DatePicker("交易时间",selection:Binding(get:{ current.occurredDate },set:{ date in
                        var next = current
                        next.occurredAt = Int64(date.timeIntervalSince1970)
                        if next.occurredAt != current.occurredAt { apply(next) }
                    }),in: ...max(Date(),current.occurredDate))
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
                            menuRow("账本", value: current.isFamilyBill ? "家庭" : "我的")
                        }.buttonStyle(.borderless)
                    } else { LabeledContent("账本",value:(current.isFamilyBill ? "家庭" : "我的") + " · 跟随原单") }
                    LabeledContent("付款人", value: current.paidByName)
                    if let checker = current.pocketCheckerLabel {
                        LabeledContent("核对人",value:checker)
                        if let stamp = current.pocketCheckedAt {
                            LabeledContent("确认时间",value:Date(timeIntervalSince1970:Double(stamp)/1000)
                                .formatted(date:.abbreviated,time:.shortened))
                        }
                    }
                    if current.paidByMemberId == DatabaseManager.shared.currentMemberId {
                        quickAccount(false)
                        if current.type == .transfer { quickAccount(true) }
                    } else {
                        LabeledContent("支付方式", value: current.paymentLabel)
                    }
                    if current.feeCents > 0 && !showsFee {
                        LabeledContent("手续费", value: MoneyFormat.display(current.feeCents, hidden: hidden)).monospacedDigit()
                    }
                    if !current.eventTag.isEmpty { LabeledContent("专项", value: current.eventTag) }
                    if editingNote {
                        TextField("备注",text:$noteDraft,axis:.vertical).lineLimit(1...4)
                        HStack {
                            Button("取消") { editingNote = false }
                            Spacer()
                            Button(current.isFamilyBill ? "保存家庭备注" : "保存备注") {
                                var next = current
                                next.note = noteDraft
                                if apply(next) { editingNote = false }
                            }
                        }.buttonStyle(.borderless)
                    } else {
                        Button { noteDraft = current.note; editingNote = true } label: {
                            LabeledContent("备注",value:current.note.isEmpty ? "添加" : hidden ? "已隐藏" : current.note)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if !hidden { BillMedia(tx: current) }
                if current.isFamilyBill {
                    Section {
                        if !current.partnerAckBy.isEmpty {
                            Label("\(current.partnerAckBy) 已阅", systemImage: "checkmark.circle")
                            if !current.partnerComment.isEmpty { Text(hidden ? "留言已隐藏" : current.partnerComment) }
                        }
                        if commenting || needsAck {
                        HStack {
                            TextField("留言（选填）", text: $comment, axis: .vertical).lineLimit(1...4)
                            Button("标为已阅") {
                                model.acknowledgeTransaction(current, comment: comment)
                                if model.problem == nil { comment = ""; commenting = false }
                            }
                            .buttonStyle(.bordered)
                        }
                        } else {
                            Button { commenting = true } label: {
                                Label(current.partnerAckBy.isEmpty ? "留言或标为已阅" : "给家人留言", systemImage:"bubble.left")
                            }
                        }
                    }
                }
                Section {
                    Button { action = .repeatBill } label: { Label("再记一笔", systemImage: "plus.square.on.square") }
                    if current.type == .expense {
                        Button { action = .refund } label: { Label("关联退款", systemImage: "arrow.uturn.backward") }
                    }
                }.tint(.primary)
            }
            .listSectionSpacing(14)
            .contentMargins(.top, 12, for: .scrollContent)
            .sensoryFeedback(.success, trigger: current.categoryId)
            .sensoryFeedback(.selection, trigger: current.ledgerId)
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.tint(.primary) }
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        if current.canRecheckPocket && !hidden {
                            Button("重新核对",systemImage:"checkmark.circle") { recheck = current }
                        }
                        Button { action = .edit } label: { Label("编辑账单", systemImage:"pencil") }
                        Button { historyOpen = true } label: { Label("修改记录", systemImage:"clock.arrow.circlepath") }
                        Divider()
                        Button(role:.destructive) { deleting = true } label: { Label("删除账单",systemImage:"trash") }
                    } label: { Label("更多", systemImage:"ellipsis.circle") }
                }
            }
            .navigationDestination(isPresented:$historyOpen) { ChangeLog(id: current.id) }
            .confirmationDialog("删除这笔账单？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    model.deleteTransaction(current)
                    if model.problem == nil { dismiss() }
                }
            }
            .ledgerAlert(model)
            .sheet(item:$recheck) { PocketRecheck(original:$0) }
            .sheet(item: $action) { item in
                if item == .amount {
                    BillNumberEditor(original:current,submit: { next in
                        guard next.id == current.id && next.updatedAt == current.updatedAt else { return false }
                        return apply(next)
                    })
                } else if item == .edit {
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
            if let id = binding.wrappedValue, !model.visibleAccounts.contains(where: { $0.id == id }) {
                Text("原账户（不可用）").tag(Optional(id))
            }
            ForEach(model.visibleAccounts) { item in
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
                            .font(.title3.weight(.semibold).monospacedDigit()).minimumScaleFactor(0.75)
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
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        }
                    }
                }
                Section {
                    LabeledContent("商户") {
                        TextField("商户名称", text: $draft.merchant).multilineTextAlignment(.trailing)
                    }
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
                Section {
                    TextField("备注", text: $draft.note, axis: .vertical).lineLimit(2...6)
                }
                if shouldLearn {
                    Section {
                        Toggle("下次优先使用这个商户的分类和账本", isOn: $remember)
                    }
                }
            }
            .navigationTitle("编辑账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.tint(.primary) }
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

    private struct Day: Identifiable {
        let id: String
        let date: Date
        var rows: [TransactionRecord]
    }

    // Some callers rank by amount. Keep that order and the original pager sequence.
    private var days: [Day] {
        let calendar = Calendar.current
        var result = [Day]()
        for tx in records {
            let day = calendar.startOfDay(for: tx.occurredDate)
            if result.last?.date != day {
                result.append(Day(id: tx.id, date: day, rows: [tx]))
            } else {
                result[result.count - 1].rows.append(tx)
            }
        }
        return result
    }

    var body: some View {
        List(days) { day in
            Section {
                ForEach(day.rows) { tx in
                    Button { detail = tx } label: { TransactionRow(tx: tx).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .billSwipeActions(tx, editing: $editing, model: model)
                }
            } header: {
                if day.date.formatted(.dateTime.month().day()) != title || !Calendar.current.isDate(day.date, equalTo: Date(), toGranularity: .year) {
                    Text(day.date.formatted(date: .abbreviated, time: .omitted))
                }
            }
        }
        .listSectionSpacing(12)
        .overlay {
            if records.isEmpty {
                ContentUnavailableView("暂无符合条件的账单", systemImage: "receipt")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detail) { BillPager($0,in:records) }
        .sheet(item: $editing) { EditTransactionSheet(tx: $0) }
    }
}
