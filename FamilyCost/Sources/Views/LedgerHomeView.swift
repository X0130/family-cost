import SwiftUI

struct LedgerHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Namespace private var scopeNS
    @State private var showAddSheet = false
    @State private var editingTransaction: TransactionRecord?
    @State private var hapticSaveTick = 0
    @State private var hapticWarnTick = 0

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    scopeAndMonthBar
                    summaryHeader
                    transactionList
                }

                if let toast = viewModel.undoToastMessage {
                    undoToastBar(message: toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: viewModel.undoToastMessage)
            .navigationTitle("家账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                QuickAddTransactionSheet(onSaved: { hapticSaveTick += 1 })
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $editingTransaction) { tx in
                EditTransactionSheet(tx: tx, onChanged: { hapticSaveTick += 1 }, onDeleted: { hapticWarnTick += 1 })
                    .presentationDetents([.medium])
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
                            viewModel.reload()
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

    private var transactionList: some View {
        List {
            if viewModel.transactions.isEmpty {
                ContentUnavailableView(
                    "本月暂无账单",
                    systemImage: "doc.text",
                    description: Text("双击手机背面截屏或点右上角快捷记一笔")
                )
            } else {
                ForEach(groupedByDay, id: \.0) { dayTitle, items in
                    Section(dayTitle) {
                        ForEach(items) { tx in
                            transactionItemRow(tx)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await viewModel.refreshFromCloud()
            hapticSaveTick += 1
        }
        .animation(.snappy(duration: 0.28), value: viewModel.transactions.map(\.id))
    }

    private func transactionItemRow(_ tx: TransactionRecord) -> some View {
        let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
        return Button {
            editingTransaction = tx
        } label: {
            TransactionRow(tx: tx)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    viewModel.toggleLedger(for: tx)
                }
                hapticSaveTick += 1
            } label: {
                Label(isFamily ? "转个人" : "转家庭", systemImage: "arrow.left.arrow.right")
            }
            .tint(.teal)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation(.snappy(duration: 0.28)) {
                    viewModel.deleteTransaction(tx)
                }
                hapticWarnTick += 1
            } label: {
                Label("删除", systemImage: "trash")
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

    private var summaryHeader: some View {
        let budgetProgress = viewModel.familyBudgetCents > 0
            ? min(Double(viewModel.totalExpenseCents) / Double(viewModel.familyBudgetCents), 1.0)
            : 0

        return VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本月净支出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(MoneyFormat.yuan(fromCents: viewModel.totalExpenseCents))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("本月收入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(MoneyFormat.yuan(fromCents: viewModel.totalIncomeCents))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.green)
                        .contentTransition(.numericText())
                }
            }

            if viewModel.scope == .family {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("家庭月预算 \(MoneyFormat.yuan(fromCents: viewModel.familyBudgetCents))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
        .padding(.bottom, 12)
        .background(Color(.systemBackground))
        .animation(.snappy(duration: 0.3), value: viewModel.totalExpenseCents)
    }

    private var groupedByDay: [(String, [TransactionRecord])] {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM月dd日 EEEE"
        formatter.locale = Locale(identifier: "zh_CN")
        let dict = Dictionary(grouping: viewModel.transactions) { tx in
            formatter.string(from: tx.occurredDate)
        }
        return dict.sorted { lhs, rhs in
            (lhs.value.first?.occurredAt ?? 0) > (rhs.value.first?.occurredAt ?? 0)
        }
    }
}

private struct TransactionRow: View {
    let tx: TransactionRecord

    var body: some View {
        let cat = BillCategory.find(tx.categoryId)
        let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID

        HStack(spacing: 12) {
            Image(systemName: cat.symbol)
                .font(.body)
                .frame(width: 34, height: 34)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.primary)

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
                            .foregroundStyle(.teal)
                    }
                }
                Text("\(cat.name) · \(tx.paymentLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(tx.type == .expense ? "-\(tx.formattedAmount)" : "+\(tx.formattedAmount)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tx.type == .expense ? Color.primary : Color.green)
        }
        .padding(.vertical, 2)
    }
}

private struct EditTransactionSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let tx: TransactionRecord
    let onChanged: () -> Void
    let onDeleted: () -> Void

    @State private var isFamily: Bool = true
    @State private var selectedCategoryId: String = "groceries"

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tx.merchant)
                            .font(.headline)
                        Text(tx.paymentLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(tx.formattedAmount)
                        .font(.title2.weight(.bold).monospacedDigit())
                }
                .padding(.horizontal)

                Picker("归属账本", selection: $isFamily) {
                    Text("家庭共同账本").tag(true)
                    Text("个人私密账本").tag(false)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onChange(of: isFamily) { _, newValue in
                    let currentIsFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                    if newValue != currentIsFamily {
                        viewModel.toggleLedger(for: tx)
                        onChanged()
                    }
                }

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(BillCategory.all.filter { $0.type == .expense }) { cat in
                        let active = selectedCategoryId == cat.id
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedCategoryId = cat.id
                            }
                            viewModel.updateCategory(for: tx, categoryId: cat.id)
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

                Spacer()

                Button(role: .destructive) {
                    viewModel.deleteTransaction(tx)
                    onDeleted()
                    dismiss()
                } label: {
                    Label("删除这笔账单", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal)
            }
            .padding(.top, 12)
            .padding(.bottom, 16)
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                selectedCategoryId = tx.categoryId
            }
        }
    }
}

private struct QuickAddTransactionSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let onSaved: () -> Void

    @State private var merchant = ""
    @State private var amountString = ""
    @State private var type: TransactionType = .expense
    @State private var categoryId = "groceries"
    @State private var isFamily = true
    @State private var selectedAccountId: String = "acc_shared_pot"
    @State private var keypadTick = 0

    private let catColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    private let padRows = [
        ["7", "8", "9"],
        ["4", "5", "6"],
        ["1", "2", "3"],
        [".", "0", "⌫"]
    ]

    private var parsedYuan: Double {
        Double(amountString) ?? 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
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

                VStack(spacing: 6) {
                    Text("¥\(amountString.isEmpty ? "0.00" : amountString)")
                        .font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(type == .expense ? Color.primary : Color.green)
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.16), value: amountString)

                    TextField("备注或商户名（可选）", text: $merchant)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.accountSummaries) { item in
                            let active = selectedAccountId == item.account.id
                            Button {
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

                LazyVGrid(columns: catColumns, spacing: 8) {
                    ForEach(BillCategory.all.filter { $0.type == type || (type == .refund && $0.id == "refund") }) { cat in
                        let active = categoryId == cat.id
                        Button {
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
                            .padding(.vertical, 8)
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

                Spacer(minLength: 4)

                VStack(spacing: 8) {
                    ForEach(padRows, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(row, id: \.self) { key in
                                Button {
                                    handleKey(key)
                                    keypadTick += 1
                                } label: {
                                    Text(key)
                                        .font(.title3.weight(.semibold).monospacedDigit())
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundStyle(Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        let acc = viewModel.accountSummaries.first(where: { $0.account.id == selectedAccountId })?.account
                        viewModel.addManualTransaction(
                            merchant: merchant,
                            amountYuan: parsedYuan,
                            type: type,
                            categoryId: categoryId,
                            ledgerId: isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
                            account: acc
                        )
                        onSaved()
                        dismiss()
                    } label: {
                        Text("完成记账")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                    .disabled(parsedYuan <= 0)
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .padding(.top, 8)
            .navigationTitle("快捷记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sensoryFeedback(.selection, trigger: keypadTick)
            .onChange(of: type) { _, newType in
                if let first = BillCategory.all.first(where: { $0.type == newType }) {
                    categoryId = first.id
                }
            }
        }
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
