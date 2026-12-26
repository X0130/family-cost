import SwiftUI

struct LedgerHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Namespace private var scopeNS
    @State private var editingTransaction: TransactionRecord?
    @State private var showPendingReview = false
    @State private var hapticSaveTick = 0
    @State private var hapticWarnTick = 0

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    scopeAndMonthBar

                    ledgerPage(for: viewModel.scope)
                        .id(viewModel.scope)
                        .transition(.opacity)
                        .animation(.snappy(duration: 0.24), value: viewModel.scope)
                }

                if let toast = viewModel.undoToastMessage {
                    undoToastBar(message: toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .background(Color(.systemGroupedBackground))
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: viewModel.undoToastMessage)
            .navigationTitle("FamilyCost")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .sheet(item: $editingTransaction) { tx in
                EditTransactionSheet(tx: tx, onChanged: { hapticSaveTick += 1 }, onDeleted: { hapticWarnTick += 1 })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showPendingReview) {
                PendingReviewSheet(onChanged: { hapticSaveTick += 1 })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sensoryFeedback(.selection, trigger: viewModel.scope)
            .sensoryFeedback(.selection, trigger: viewModel.selectedMonth)
            .sensoryFeedback(.success, trigger: hapticSaveTick)
            .sensoryFeedback(.warning, trigger: hapticWarnTick)
        }
    }

    private var scopeAndMonthBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(ViewScope.allCases) { scope in
                    let selected = viewModel.scope == scope
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            viewModel.scope = scope
                        }
                    } label: {
                        Text(scope.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(Color(.systemBackground))
                                        .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "scopeThumb", in: scopeNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: viewModel.scope)

            HStack(spacing: 4) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        viewModel.shiftMonth(by: -1)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .frame(width: 24, height: 28)
                }
                Text(viewModel.selectedMonthTitle)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        viewModel.shiftMonth(by: 1)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 24, height: 28)
                }
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 6)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private func ledgerPage(for pageScope: ViewScope) -> some View {
        let pageTxs = viewModel.transactions(for: pageScope)
        let groups = groupedByDay(for: pageTxs)

        return ScrollView {
            VStack(spacing: 0) {
                summaryHeader(for: pageScope)

                if !viewModel.pendingReviewTransactions.isEmpty {
                    Button {
                        showPendingReview = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "bell.badge.fill")
                                .foregroundStyle(Color.orange)
                            Text("有 \(viewModel.pendingReviewTransactions.count) 笔账单待确认 · 点击核对")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    }
                    .buttonStyle(.plain)
                }

                if pageTxs.isEmpty {
                    ContentUnavailableView(
                        "本月暂无\(pageScope.rawValue)账单",
                        systemImage: "doc.text",
                        description: Text("左右滑动可切换页面，双击背面截屏或点底部 + 记一笔")
                    )
                    .padding(.top, 56)
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(groups, id: \.0) { dayTitle, items in
                            dayCard(dayTitle: dayTitle, items: items, pageScope: pageScope)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                    .animation(.snappy(duration: 0.28), value: pageTxs.map(\.id))
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .refreshable {
            await viewModel.refreshFromCloud()
            hapticSaveTick += 1
        }
    }

    private func dayCard(dayTitle: String, items: [TransactionRecord], pageScope: ViewScope) -> some View {
        let dayExp = items.reduce(0) { $0 + $1.netCost }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(dayTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.secondary)
                Spacer()
                if dayExp != 0 {
                    Text("净支出 \(MoneyFormat.yuan(fromCents: dayExp))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, tx in
                    transactionItemRow(tx, pageScope: pageScope)
                    if index < items.count - 1 {
                        Divider()
                            .padding(.leading, 58)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func transactionItemRow(_ tx: TransactionRecord, pageScope: ViewScope) -> some View {
        let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
        return Button {
            editingTransaction = tx
        } label: {
            TransactionRow(tx: tx, showLedgerPrefix: pageScope == .all)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                editingTransaction = tx
            } label: {
                Label("编辑备注与详情", systemImage: "square.and.pencil")
            }

            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    viewModel.toggleLedger(for: tx)
                }
                hapticSaveTick += 1
            } label: {
                Label(isFamily ? "转入个人账本" : "转入家庭账本", systemImage: "arrow.left.arrow.right")
            }

            Button(role: .destructive) {
                withAnimation(.snappy(duration: 0.28)) {
                    viewModel.deleteTransaction(tx)
                }
                hapticWarnTick += 1
            } label: {
                Label("删除账单", systemImage: "trash")
            }
        }
    }

    private func undoToastBar(message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "trash.circle.fill")
                .foregroundStyle(Color.orange)
            Text(message)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer()
            Button("撤销") {
                withAnimation(.snappy(duration: 0.28)) {
                    viewModel.undoLastDelete()
                }
                hapticSaveTick += 1
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.teal)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 12, y: 4)
    }

    private func summaryHeader(for pageScope: ViewScope) -> some View {
        let expenseCents = viewModel.totalExpenseCents(for: pageScope)
        let incomeCents = viewModel.totalIncomeCents(for: pageScope)
        let budgetProgress = viewModel.familyBudgetCents > 0
            ? min(Double(max(0, expenseCents)) / Double(viewModel.familyBudgetCents), 1.0)
            : 0

        return VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(pageScope.rawValue)本月净支出")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Text(MoneyFormat.yuan(fromCents: expenseCents))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("本月收入")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Text(MoneyFormat.yuan(fromCents: incomeCents))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.green)
                        .contentTransition(.numericText())
                }
            }

            if pageScope == .family {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("家庭月预算 \(MoneyFormat.yuan(fromCents: viewModel.familyBudgetCents))")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Text("已用 \(Int(budgetProgress * 100))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(budgetProgress > 0.85 ? Color.red : Color.secondary)
                            .contentTransition(.numericText())
                    }
                    ProgressView(value: budgetProgress)
                        .tint(budgetProgress > 0.85 ? Color.red : Color.teal)
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: budgetProgress)
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
        .animation(.snappy(duration: 0.3), value: expenseCents)
    }

    private func groupedByDay(for list: [TransactionRecord]) -> [(String, [TransactionRecord])] {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM月dd日 EEEE"
        formatter.locale = Locale(identifier: "zh_CN")
        let dict = Dictionary(grouping: list) { tx in
            formatter.string(from: tx.occurredDate)
        }
        return dict.sorted { lhs, rhs in
            (lhs.value.first?.occurredAt ?? 0) > (rhs.value.first?.occurredAt ?? 0)
        }
    }
}

private struct TransactionRow: View {
    let tx: TransactionRecord
    var showLedgerPrefix: Bool = false

    private var amountText: String {
        switch tx.type {
        case .expense: return "-\(tx.formattedAmount)"
        case .transfer: return "⇄ \(tx.formattedAmount)"
        case .income, .refund: return "+\(tx.formattedAmount)"
        }
    }

    private var amountColor: Color {
        switch tx.type {
        case .expense: return Color.primary
        case .transfer: return Color.secondary
        case .income: return Color.green
        case .refund: return Color.teal
        }
    }

    var body: some View {
        let cat = BillCategory.find(tx.categoryId)
        let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
        let prefix = showLedgerPrefix ? (isFamily ? "家庭 · " : "个人 · ") : ""

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: cat.symbol)
                .font(.body)
                .frame(width: 34, height: 34)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Color.primary)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(tx.merchant)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if isFamily {
                        Text(tx.paidByName)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(Color.teal)
                    }
                    if !tx.eventTag.isEmpty {
                        Text("#\(tx.eventTag)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(Color.orange)
                    }
                    if tx.needsReview {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                    }
                }
                Text("\(prefix)\(cat.name) · \(tx.paymentLabel)")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)

                if !tx.note.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "text.bubble")
                            .font(.caption2)
                        Text(tx.note)
                            .font(.caption)
                            .lineLimit(2)
                    }
                    .foregroundStyle(Color.teal)
                    .padding(.top, 1)
                }

                if !tx.partnerAckBy.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.thumbsup.fill")
                            .font(.caption2)
                        Text(tx.partnerComment.isEmpty ? "\(tx.partnerAckBy)已阅" : "\(tx.partnerAckBy)已阅 · \(tx.partnerComment)")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.secondary)
                }
            }

            Spacer(minLength: 8)

            Text(amountText)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(amountColor)
        }
    }
}

private struct EditTransactionSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let tx: TransactionRecord
    let onChanged: () -> Void
    let onDeleted: () -> Void

    @State private var isFamily: Bool = true
    @State private var persistedFamily: Bool?
    @State private var selectedCategoryId: String = "groceries"
    @State private var merchantText: String = ""
    @State private var noteText: String = ""
    @State private var eventTagText: String = ""
    @State private var partnerCommentInput: String = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(merchantText.isEmpty ? tx.merchant : merchantText)
                                .font(.headline)
                            Text(tx.paymentLabel)
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Text(tx.formattedAmount)
                            .font(.title2.weight(.bold).monospacedDigit())
                    }
                    .padding(.horizontal)

                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "storefront")
                                .foregroundStyle(Color.secondary)
                                .frame(width: 20)
                            TextField("商户或账单标题", text: $merchantText)
                                .font(.subheadline)
                                .submitLabel(.next)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))

                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "pencil.line")
                                .foregroundStyle(Color.teal)
                                .frame(width: 20)
                                .padding(.top, 2)
                            TextField("备注：具体干了什么（如：周末买菜、给爸妈买水果）", text: $noteText, axis: .vertical)
                                .font(.subheadline)
                                .lineLimit(1...3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "tag")
                                .foregroundStyle(Color.orange)
                                .frame(width: 20)
                            TextField("家庭专项事件标签（可选，如：房子装修、国庆旅游）", text: $eventTagText)
                                .font(.subheadline)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(BillCategory.presetEventTags, id: \.self) { tag in
                                    let active = eventTagText == tag
                                    Button {
                                        eventTagText = active ? "" : tag
                                    } label: {
                                        Text("#\(tag)")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(
                                                active ? Color.orange : Color(.secondarySystemFill),
                                                in: RoundedRectangle(cornerRadius: 6)
                                            )
                                            .foregroundStyle(active ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)

                    if isFamily {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("给另一半留句话（如：辛苦啦、很划算）", text: $partnerCommentInput)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))

                                Button {
                                    viewModel.acknowledgeTransaction(tx, comment: partnerCommentInput)
                                    onChanged()
                                } label: {
                                    Label("已阅", systemImage: "hand.thumbsup.fill")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.teal)
                            }
                        }
                        .padding(.horizontal)
                    }

                    Picker("归属账本", selection: $isFamily) {
                        Text("家庭共同账本").tag(true)
                        Text("个人私密账本").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .onChange(of: isFamily) { _, newValue in
                        guard let persisted = persistedFamily, newValue != persisted else { return }
                        viewModel.toggleLedger(for: tx)
                        guard viewModel.problem == nil else { isFamily = persisted; return }
                        persistedFamily = newValue
                        onChanged()
                    }

                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(BillCategory.all.filter { tx.refundOf != nil ? false : tx.type == .refund ? $0.type == .expense : $0.type == tx.type }) { cat in
                            let active = selectedCategoryId == cat.id
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedCategoryId = cat.id
                                }
                                viewModel.updateCategory(for: tx, categoryId: cat.id)
                                guard viewModel.problem == nil else { selectedCategoryId = tx.categoryId; return }
                                onChanged()
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: cat.symbol)
                                        .font(.body)
                                    Text(cat.name)
                                        .font(.caption2.weight(.medium))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    active ? Color.teal : Color(.secondarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .foregroundStyle(active ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)

                    Button(role: .destructive) {
                        viewModel.deleteTransaction(tx)
                        guard viewModel.problem == nil else { return }
                        onDeleted()
                        dismiss()
                    } label: {
                        Label("删除这笔账单", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal)
                    .padding(.top, 4)
                }
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveDetailsIfNeeded()
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                selectedCategoryId = tx.categoryId
                merchantText = tx.merchant
                persistedFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                noteText = tx.note
                eventTagText = tx.eventTag
                partnerCommentInput = tx.partnerComment
            }
        }
    }

    private func saveDetailsIfNeeded() {
        let cleanMerchant = merchantText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTag = eventTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanMerchant != tx.merchant || cleanNote != tx.note || cleanTag != tx.eventTag || tx.needsReview {
            viewModel.updateTransactionDetails(for: tx, merchant: cleanMerchant, note: cleanNote, eventTag: cleanTag)
                        guard viewModel.problem == nil else { return }
            onChanged()
        }
    }
}

struct QuickAddTransactionSheet: View {
    private enum InputField {
        case note
        case merchant
    }

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let initialScope: ViewScope
    let onSaved: () -> Void

    @State private var merchant = ""
    @State private var note = ""
    @State private var eventTag = ""
    @State private var amountString = ""
    @State private var type: TransactionType = .expense
    @State private var categoryId = "groceries"
    @State private var isFamily = true
    @State private var selectedAccountId: String = "acc_shared_pot"
    @State private var targetId = ""
    @State private var feeText = ""
    @State private var date = Date()
    @State private var refundId = ""
    @State private var originals: [TransactionRecord] = []
    private var ledger: String { isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID }
    @State private var keypadTick = 0
    @FocusState private var focusedField: InputField?

    private let catColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    private let padRows = [
        ["7", "8", "9"],
        ["4", "5", "6"],
        ["1", "2", "3"],
        [".", "0", "⌫"]
    ]

    private var parsedYuan: Double {
        Double(MoneyFormat.parse(amountString) ?? 0) / 100
    }

    var body: some View {
        NavigationStack {
            ScrollView { VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
                        Text("转账").tag(TransactionType.transfer)
                    }
                    .pickerStyle(.segmented)

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            isFamily.toggle()
                        }
                        keypadTick += 1
                    } label: {
                        Text(isFamily ? "家庭账本" : "个人账本")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                (isFamily ? Color.teal : Color.gray).opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .foregroundStyle(isFamily ? Color.teal : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)

                Text("¥\(amountString.isEmpty ? "0.00" : amountString)")
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(type == .expense ? Color.primary : Color.green)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.16), value: amountString)
                    .onTapGesture {
                        focusedField = nil
                    }

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil.line")
                            .font(.subheadline)
                            .foregroundStyle(Color.teal)
                        TextField("备注：具体干了什么（如：周末买菜、给爸妈买水果）", text: $note)
                            .font(.subheadline)
                            .focused($focusedField, equals: .note)
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))

                    HStack(spacing: 8) {
                        Image(systemName: "storefront")
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                        TextField("商户或标题（可选，如：山姆、盒马）", text: $merchant)
                            .font(.subheadline)
                            .focused($focusedField, equals: .merchant)
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.accountSummaries) { item in
                            let active = selectedAccountId == item.account.id
                            Button {
                                focusedField = nil
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedAccountId = item.account.id
                                    isFamily = item.account.scope == .shared
                                }
                                keypadTick += 1
                            } label: {
                                Text(item.account.name)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        active ? Color.teal : Color(.secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 7)
                                    )
                                    .foregroundStyle(active ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                DatePicker("交易时间", selection: $date, in: ...Date()).font(.caption).padding(.horizontal)
                if type == .transfer {
                    HStack {
                        Picker("转入", selection: $targetId) {
                            Text("选择转入账户").tag("")
                            ForEach(viewModel.accountSummaries.filter { $0.account.id != selectedAccountId }) { item in
                                Text(item.account.name).tag(item.account.id)
                            }
                        }
                        TextField("手续费（元）", text: $feeText).keyboardType(.decimalPad)
                    }.padding(.horizontal)
                    .onChange(of: selectedAccountId) { _, _ in targetId = "" }
                } else if type == .refund {
                    Picker("关联原消费", selection: $refundId) {
                        Text("未关联退款").tag("")
                        ForEach(originals) { item in
                            Text("\(item.occurredDate.formatted(date: .numeric, time: .omitted)) · \(item.merchant) · \(item.formattedAmount)").tag(item.id)
                        }
                    }.task(id: ledger) {
                        refundId = ""
                        do { originals = try DatabaseManager.shared.expenses(ledger: ledger) }
                        catch { viewModel.problem = error.localizedDescription }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(BillCategory.presetEventTags, id: \.self) { tag in
                            let active = eventTag == tag
                            Button {
                                focusedField = nil
                                eventTag = active ? "" : tag
                                keypadTick += 1
                            } label: {
                                Text("#\(tag)")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        active ? Color.orange : Color(.secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                                    .foregroundStyle(active ? Color.white : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                LazyVGrid(columns: catColumns, spacing: 8) {
                    ForEach(BillCategory.all.filter { $0.type == type || (type == .refund && $0.id == "refund") }) { cat in
                        let active = categoryId == cat.id
                        Button {
                            focusedField = nil
                            withAnimation(.snappy(duration: 0.18)) {
                                categoryId = cat.id
                            }
                            keypadTick += 1
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: cat.symbol)
                                    .font(.subheadline)
                                Text(cat.name)
                                    .font(.caption2.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                active ? Color.teal.opacity(0.16) : Color(.secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .foregroundStyle(active ? Color.teal : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)

                Spacer(minLength: 2)

                if focusedField == nil {
                    VStack(spacing: 7) {
                        ForEach(padRows, id: \.self) { row in
                            HStack(spacing: 7) {
                                ForEach(row, id: \.self) { key in
                                    Button {
                                        handleKey(key)
                                        keypadTick += 1
                                    } label: {
                                        Text(key)
                                            .font(.title3.weight(.semibold).monospacedDigit())
                                            .frame(maxWidth: .infinity, minHeight: 42)
                                            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                            .foregroundStyle(Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Button {
                            commitSave()
                        } label: {
                            Text("完成记账")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)
                        .disabled(parsedYuan <= 0)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    Button {
                        focusedField = nil
                    } label: {
                        Text("收起文字键盘 · 输入金额")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .tint(.teal)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            }
            }
            .animation(.snappy(duration: 0.22), value: focusedField)
            .padding(.top, 8)
            .navigationTitle("快捷记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        commitSave()
                    }
                    .disabled(parsedYuan <= 0)
                }
            }
            .sensoryFeedback(.selection, trigger: keypadTick)
            .onAppear {
                isFamily = (initialScope != .personal)
                if let match = viewModel.accountSummaries.first(where: { $0.account.scope == (isFamily ? .shared : .private) }) {
                    selectedAccountId = match.account.id
                }
            }
            .onChange(of: type) { _, newType in
                if let first = BillCategory.all.first(where: { $0.type == newType }) {
                    categoryId = first.id
                }
            }
        }
    }

    private func commitSave() {
        guard parsedYuan > 0 else { return }
        let acc = viewModel.accountSummaries.first(where: { $0.account.id == selectedAccountId })?.account
        guard let acc else { viewModel.problem = "请选择付款账户"; return }
        guard let fee = MoneyFormat.parse(type == .transfer && !feeText.isEmpty ? feeText : "0") else {
            viewModel.problem = "手续费最多保留两位小数"; return
        }
        guard viewModel.addManualTransaction(
            merchant: merchant,
            note: note,
            eventTag: eventTag,
            amountYuan: parsedYuan,
            type: type,
            categoryId: categoryId,
            ledgerId: isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            account: acc,
            target: type == .transfer && !targetId.isEmpty ? targetId : nil,
            fee: fee, refundOf: refundId.isEmpty ? nil : refundId, date: date
        ) else { return }
        onSaved()
        dismiss()
    }

    private func handleKey(_ key: String) {
        if key == "⌫" {
            if !amountString.isEmpty { amountString.removeLast() }
            return
        }
        if key == "." {
            if amountString.contains(".") { return }
            amountString = amountString.isEmpty ? "0." : amountString + "."
            return
        }
        if let dotIdx = amountString.firstIndex(of: ".") {
            let decimals = amountString.distance(from: dotIdx, to: amountString.endIndex) - 1
            if decimals >= 2 { return }
        }
        if amountString.count >= 9 { return }
        amountString = (amountString == "0") ? key : amountString + key
    }
}


private struct PendingReviewSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let onChanged: () -> Void
    @State private var sources: [String:String] = [:]
    @State private var targets: [String:String] = [:]

    var body: some View {
        NavigationStack {
            List {
                if viewModel.pendingReviewTransactions.isEmpty {
                    ContentUnavailableView("全部已确认", systemImage: "checkmark.seal.fill", description: Text("当前没有待确认的自动账单"))
                } else {
                    ForEach(viewModel.pendingReviewTransactions) { tx in
                        let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(tx.merchant)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(tx.formattedAmount)
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                            }
                            Text("\(BillCategory.find(tx.categoryId).name) · \(tx.paymentLabel) · \(isFamily ? "家庭账本" : "个人账本")")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Text(tx.occurredDate.formatted()).font(.caption2)
                            if let id = tx.duplicateOf {
                                Text("疑似重复，暂未计入。确认保留两笔，或删除本笔。").foregroundStyle(.orange)
                                if let old = viewModel.allMonthTransactions.first(where: { $0.id == id }) {
                                    Text("已有：\(old.merchant) · \(old.formattedAmount) · \(old.occurredDate.formatted())").font(.caption)
                                }
                            }
                            if tx.unresolvedTransfer {
                                Picker("转出", selection: Binding(get: { sources[tx.id] ?? tx.accountId ?? "" }, set: { sources[tx.id] = $0 })) {
                                    Text("请选择").tag("")
                                    ForEach(viewModel.accountSummaries) { Text($0.account.name).tag($0.account.id) }
                                }
                                Picker("转入", selection: Binding(get: { targets[tx.id] ?? "" }, set: { targets[tx.id] = $0 })) {
                                    Text("请选择").tag("")
                                    ForEach(viewModel.accountSummaries) { Text($0.account.name).tag($0.account.id) }
                                }
                            }
                            HStack(spacing: 8) {
                                Button(tx.duplicateOf == nil ? "确认无误" : "保留两笔") {
                                    viewModel.confirmReview(for: tx, source: sources[tx.id] ?? tx.accountId, target: targets[tx.id])
                        guard viewModel.problem == nil else { return }
                                    onChanged()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.teal)
                                .font(.caption.weight(.semibold))

                                Button(isFamily ? "切至个人" : "转入家庭") {
                                    viewModel.toggleLedger(for: tx)
                                    guard viewModel.problem == nil else { return }
                                    onChanged()
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))

                                Spacer()

                                Button(role: .destructive) {
                                    viewModel.deleteTransaction(tx)
                                    onChanged()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("待确认账单")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
