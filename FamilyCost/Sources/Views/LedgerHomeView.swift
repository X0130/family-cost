import SwiftUI

struct LedgerHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Namespace private var scopeNS
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var searchText = ""
    @State private var filterCategoryId = ""
    @State private var filterMemberName = ""
    @State private var editingTransaction: TransactionRecord?
    @State private var showPendingReview = false
    @State private var hapticSaveTick = 0
    @State private var hapticWarnTick = 0

    private var hasActiveFilter: Bool {
        !filterCategoryId.isEmpty || !filterMemberName.isEmpty
    }

    private var distinctMemberNames: [String] {
        Array(Set(viewModel.allMonthTransactions.map(\.paidByName).filter { !$0.isEmpty })).sorted()
    }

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
                        .padding(.bottom, 92)
                }
            }
            .background(Color(.systemGroupedBackground))
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: viewModel.undoToastMessage)
            .navigationTitle("FamilyCost")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索商户、备注或标签")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Menu("按分类筛选") {
                            Button(filterCategoryId.isEmpty ? "✓ 全部分类" : "全部分类") {
                                filterCategoryId = ""
                            }
                            ForEach(BillCategory.all.filter { $0.type == .expense }) { cat in
                                Button(filterCategoryId == cat.id ? "✓ \(cat.name)" : cat.name) {
                                    filterCategoryId = cat.id
                                }
                            }
                        }

                        if !distinctMemberNames.isEmpty {
                            Menu("按成员筛选") {
                                Button(filterMemberName.isEmpty ? "✓ 全部成员" : "全部成员") {
                                    filterMemberName = ""
                                }
                                ForEach(distinctMemberNames, id: \.self) { member in
                                    Button(filterMemberName == member ? "✓ \(member)" : member) {
                                        filterMemberName = member
                                    }
                                }
                            }
                        }

                        if hasActiveFilter {
                            Divider()
                            Button("清除筛选", role: .destructive) {
                                filterCategoryId = ""
                                filterMemberName = ""
                            }
                        }
                    } label: {
                        Image(systemName: hasActiveFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .foregroundStyle(hasActiveFilter ? Color.teal : Color.primary)
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            hideAmounts.toggle()
                        }
                        hapticSaveTick += 1
                    } label: {
                        Image(systemName: hideAmounts ? "eye.slash" : "eye")
                            .foregroundStyle(Color.primary)
                    }
                    .accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
                }
            }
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

    private func filteredTransactions(for pageScope: ViewScope) -> [TransactionRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return viewModel.transactions(for: pageScope).filter { tx in
            if !filterCategoryId.isEmpty && tx.categoryId != filterCategoryId { return false }
            if !filterMemberName.isEmpty && tx.paidByName != filterMemberName { return false }
            if !q.isEmpty {
                let catName = BillCategory.find(tx.categoryId).name.lowercased()
                let hay = "\(tx.merchant) \(tx.note) \(tx.eventTag) \(tx.paymentLabel) \(catName)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private func ledgerPage(for pageScope: ViewScope) -> some View {
        let pageTxs = filteredTransactions(for: pageScope)
        let groups = groupedByDay(for: pageTxs)

        return ScrollView {
            VStack(spacing: 0) {
                summaryHeader(for: pageScope)

                if hasActiveFilter {
                    HStack(spacing: 8) {
                        if !filterCategoryId.isEmpty {
                            Text("分类：\(BillCategory.find(filterCategoryId).name)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.teal.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.teal)
                        }
                        if !filterMemberName.isEmpty {
                            Text("成员：\(filterMemberName)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.teal.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.teal)
                        }
                        Spacer()
                        Button("清除") {
                            filterCategoryId = ""
                            filterMemberName = ""
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }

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
        .contentMargins(.bottom, 108, for: .scrollContent)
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
                    Text("净支出 \(MoneyFormat.display(dayExp, hidden: hideAmounts))")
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
            TransactionRow(tx: tx, showLedgerPrefix: pageScope == .all, hideAmounts: hideAmounts)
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
                    Text(MoneyFormat.display(expenseCents, hidden: hideAmounts))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("本月收入")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Text(MoneyFormat.display(incomeCents, hidden: hideAmounts))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.green)
                        .contentTransition(.numericText())
                }
            }

            if pageScope == .family {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("家庭月预算 \(MoneyFormat.display(viewModel.familyBudgetCents, hidden: hideAmounts))")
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
    var hideAmounts: Bool = false

    private var amountText: String {
        if hideAmounts { return "¥****" }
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
    @State private var showMoreOptions: Bool = false

    private var availableCategories: [BillCategory] {
        if tx.refundOf != nil { return [] }
        return BillCategory.all.filter { tx.type == .refund ? $0.type == .expense : $0.type == tx.type }
    }

    private var signedAmountText: String {
        switch tx.type {
        case .expense: return "-\(tx.formattedAmount)"
        case .transfer: return "⇄ \(tx.formattedAmount)"
        case .income, .refund: return "+\(tx.formattedAmount)"
        }
    }

    private var formattedTime: String {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: tx.occurredDate)
    }

    var body: some View {
        NavigationStack {
            List {
                // Apple Wallet minimalist hero header
                Section {
                    VStack(spacing: 6) {
                        Text(signedAmountText)
                            .font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(tx.type == .expense ? Color.primary : Color.teal)
                        Text("\(tx.paymentLabel) · \(formattedTime)")
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0))

                // Core 3 clean native iOS rows
                Section {
                    HStack {
                        Text("商户")
                            .foregroundStyle(Color.secondary)
                        TextField("输入商户或标题", text: $merchantText)
                            .multilineTextAlignment(.trailing)
                    }

                    if !availableCategories.isEmpty {
                        Picker("分类", selection: $selectedCategoryId) {
                            ForEach(availableCategories) { cat in
                                Label(cat.name, systemImage: cat.symbol).tag(cat.id)
                            }
                        }
                        .onChange(of: selectedCategoryId) { _, newCat in
                            guard newCat != tx.categoryId else { return }
                            viewModel.updateCategory(for: tx, categoryId: newCat)
                            guard viewModel.problem == nil else { selectedCategoryId = tx.categoryId; return }
                            onChanged()
                        }
                    }

                    Picker("账本", selection: $isFamily) {
                        Text("家庭").tag(true)
                        Text("个人").tag(false)
                    }
                    .onChange(of: isFamily) { _, newValue in
                        guard let persisted = persistedFamily, newValue != persisted else { return }
                        viewModel.toggleLedger(for: tx)
                        guard viewModel.problem == nil else { isFamily = persisted; return }
                        persistedFamily = newValue
                        onChanged()
                    }
                }

                // Clean Apple Notes-style remark box
                Section("备注") {
                    TextField("添加备注...", text: $noteText, axis: .vertical)
                        .lineLimit(2...5)
                }

                // Secondary options tucked cleanly behind DisclosureGroup
                Section {
                    DisclosureGroup("更多选项", isExpanded: $showMoreOptions) {
                        Picker("专项标签", selection: $eventTagText) {
                            Text("无").tag("")
                            ForEach(BillCategory.presetEventTags, id: \.self) { tag in
                                Text("#\(tag)").tag(tag)
                            }
                        }

                        if isFamily {
                            HStack(spacing: 10) {
                                TextField("给另一半留言...", text: $partnerCommentInput)
                                Button("已阅") {
                                    viewModel.acknowledgeTransaction(tx, comment: partnerCommentInput)
                                    guard viewModel.problem == nil else { return }
                                    onChanged()
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.teal)
                            }
                        }
                    }
                }

                // Native iOS centered destructive action
                Section {
                    Button(role: .destructive) {
                        viewModel.deleteTransaction(tx)
                        guard viewModel.problem == nil else { return }
                        onDeleted()
                        dismiss()
                    } label: {
                        Text("删除账单")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        saveDetailsIfNeeded()
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                persistedFamily = isFamily
                selectedCategoryId = tx.categoryId
                merchantText = tx.merchant
                noteText = tx.note
                eventTagText = tx.eventTag
                partnerCommentInput = tx.partnerComment
                showMoreOptions = !tx.eventTag.isEmpty || !tx.partnerComment.isEmpty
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
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let initialScope: ViewScope
    let onSaved: () -> Void

    @State private var amountString = ""
    @State private var type: TransactionType = .expense
    @State private var categoryId = "groceries"
    @State private var isFamily = true
    @State private var selectedAccountId: String = "acc_shared_pot"
    @State private var note = ""
    @State private var merchant = ""
    @State private var eventTag = ""
    @State private var targetId = ""
    @State private var feeText = ""
    @State private var date = Date()
    @State private var refundId = ""
    @State private var originals: [TransactionRecord] = []
    @State private var showMoreOptions = false
    @FocusState private var amountFocused: Bool

    private var ledger: String { isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID }

    private var parsedYuan: Double {
        Double(MoneyFormat.parse(amountString) ?? 0) / 100
    }

    private var availableCategories: [BillCategory] {
        BillCategory.all.filter { type == .refund ? $0.type == .expense : $0.type == type }
    }

    var body: some View {
        NavigationStack {
            List {
                // Apple Cash minimalist hero section
                Section {
                    VStack(spacing: 16) {
                        Picker("类型", selection: $type) {
                            Text("支出").tag(TransactionType.expense)
                            Text("收入").tag(TransactionType.income)
                            Text("退款").tag(TransactionType.refund)
                            Text("转账").tag(TransactionType.transfer)
                        }
                        .pickerStyle(.segmented)

                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("¥")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.secondary)
                            TextField("0.00", text: $amountString)
                                .font(.system(size: 46, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(type == .expense ? Color.primary : Color.teal)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                                .focused($amountFocused)
                                .frame(minWidth: 120, maxWidth: 240)
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                // Core 3 clean native iOS rows
                Section {
                    Picker("账本", selection: $isFamily) {
                        Text("家庭").tag(true)
                        Text("个人").tag(false)
                    }

                    if type != .transfer && !(type == .refund && !refundId.isEmpty) {
                        Picker("分类", selection: $categoryId) {
                            ForEach(availableCategories) { cat in
                                Label(cat.name, systemImage: cat.symbol).tag(cat.id)
                            }
                        }
                    }

                    Picker(type == .transfer ? "转出账户" : "账户", selection: $selectedAccountId) {
                        ForEach(viewModel.accountSummaries) { item in
                            Text(item.account.name).tag(item.account.id)
                        }
                    }
                    .onChange(of: selectedAccountId) { _, newId in
                        if let acc = viewModel.accountSummaries.first(where: { $0.account.id == newId })?.account {
                            isFamily = (acc.scope == .shared)
                        }
                        if type == .transfer { targetId = "" }
                    }

                    if type == .transfer {
                        Picker("转入账户", selection: $targetId) {
                            Text("请选择").tag("")
                            ForEach(viewModel.accountSummaries.filter { $0.account.id != selectedAccountId }) { item in
                                Text(item.account.name).tag(item.account.id)
                            }
                        }
                        HStack {
                            Text("手续费")
                                .foregroundStyle(Color.secondary)
                            TextField("0.00（可选）", text: $feeText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                    } else if type == .refund {
                        Picker("关联原消费", selection: $refundId) {
                            Text("不关联原单").tag("")
                            ForEach(originals) { item in
                                Text("\(item.occurredDate.formatted(date: .numeric, time: .omitted)) · \(item.merchant) · \(item.formattedAmount)").tag(item.id)
                            }
                        }
                        .task(id: ledger) {
                            refundId = ""
                            do { originals = try DatabaseManager.shared.expenses(ledger: ledger) }
                            catch { viewModel.problem = error.localizedDescription }
                        }
                    }
                }

                // Clean single remark field
                Section("备注") {
                    TextField("添加备注...", text: $note)
                }

                // Optional fields neatly collapsed
                Section {
                    DisclosureGroup("更多选项", isExpanded: $showMoreOptions) {
                        HStack {
                            Text("商户")
                                .foregroundStyle(Color.secondary)
                            TextField("可选（默认用分类名）", text: $merchant)
                                .multilineTextAlignment(.trailing)
                        }
                        DatePicker("交易时间", selection: $date, in: ...Date())
                        Picker("专项标签", selection: $eventTag) {
                            Text("无").tag("")
                            ForEach(BillCategory.presetEventTags, id: \.self) { tag in
                                Text("#\(tag)").tag(tag)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        commitSave()
                    }
                    .fontWeight(.semibold)
                    .disabled(parsedYuan <= 0)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { amountFocused = false }
                }
            }
            .onAppear {
                isFamily = (initialScope != .personal)
                if let match = viewModel.accountSummaries.first(where: { $0.account.scope == (isFamily ? .shared : .private) }) {
                    selectedAccountId = match.account.id
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    amountFocused = true
                }
            }
            .onChange(of: type) { _, newType in
                if let first = BillCategory.all.first(where: { newType == .refund ? $0.type == .expense : $0.type == newType }) {
                    categoryId = first.id
                }
            }
        }
    }

    private func commitSave() {
        guard parsedYuan > 0 else { return }
        let acc = viewModel.accountSummaries.first(where: { $0.account.id == selectedAccountId })?.account
        let fee = feeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : (MoneyFormat.parse(feeText) ?? -1)
        if fee < 0 { viewModel.problem = "请填写有效手续费"; return }
        if viewModel.addManualTransaction(
            merchant: merchant,
            note: note,
            eventTag: eventTag,
            amountYuan: parsedYuan,
            type: type,
            categoryId: categoryId,
            ledgerId: isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            account: acc,
            target: targetId.isEmpty ? nil : targetId,
            fee: fee,
            refundOf: refundId.isEmpty ? nil : refundId,
            date: date
        ) {
            onSaved()
            dismiss()
        }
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
