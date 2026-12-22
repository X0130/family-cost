import SwiftUI

struct LedgerHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showAddSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("账本视图", selection: $viewModel.scope) {
                    ForEach(ViewScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .onChange(of: viewModel.scope) { _, _ in
                    viewModel.reload()
                }

                summaryHeader

                List {
                    if viewModel.transactions.isEmpty {
                        ContentUnavailableView(
                            "本月暂无账单",
                            systemImage: "doc.text",
                            description: Text("双击手机背面截屏或点右上角手动记一笔")
                        )
                    } else {
                        ForEach(groupedByDay, id: \.0) { dayTitle, items in
                            Section(dayTitle) {
                                ForEach(items) { tx in
                                    TransactionRow(tx: tx)
                                        .swipeActions(edge: .leading) {
                                            Button {
                                                viewModel.toggleLedger(for: tx)
                                            } label: {
                                                let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
                                                Label(isFamily ? "转个人" : "转家庭", systemImage: "arrow.left.arrow.right")
                                            }
                                            .tint(.teal)
                                        }
                                        .swipeActions(edge: .trailing, role: .destructive) {
                                            Button(role: .destructive) {
                                                viewModel.deleteTransaction(tx)
                                            } label: {
                                                Label("删除", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("家账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddTransactionSheet()
            }
        }
    }

    private var summaryHeader: some View {
        let budgetProgress = viewModel.familyBudgetCents > 0
            ? min(Double(viewModel.totalExpenseCents) / Double(viewModel.familyBudgetCents), 1.0)
            : 0

        return VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本月支出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(MoneyFormat.yuan(fromCents: viewModel.totalExpenseCents))
                        .font(.title2.weight(.bold).monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("本月收入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(MoneyFormat.yuan(fromCents: viewModel.totalIncomeCents))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.green)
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
                            .foregroundStyle(budgetProgress > 0.85 ? .red : .secondary)
                    }
                    ProgressView(value: budgetProgress)
                        .tint(budgetProgress > 0.85 ? .red : .teal)
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
        .background(Color(.systemBackground))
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
                .foregroundStyle(tx.type == .expense ? .primary : .green)
        }
        .padding(.vertical, 2)
    }
}

private struct AddTransactionSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var merchant = ""
    @State private var amountText = ""
    @State private var type: TransactionType = .expense
    @State private var categoryId = "groceries"
    @State private var isFamily = true
    @State private var selectedAccountId: String = "acc_shared_pot"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)

                    TextField("金额（元）", text: $amountText)
                        .keyboardType(.decimalPad)

                    TextField("商户或说明", text: $merchant)
                }

                Section("归属与账户") {
                    Toggle("记入家庭共同账本", isOn: $isFamily)
                    Picker("分类", selection: $categoryId) {
                        ForEach(BillCategory.all.filter { $0.type == type }) { cat in
                            Text(cat.name).tag(cat.id)
                        }
                    }
                    Picker("账户", selection: $selectedAccountId) {
                        ForEach(viewModel.accountSummaries) { item in
                            Text(item.account.name).tag(item.account.id)
                        }
                    }
                }
            }
            .navigationTitle("记一笔")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let amount = Double(amountText) ?? 0
                        let acc = viewModel.accountSummaries.first(where: { $0.account.id == selectedAccountId })?.account
                        viewModel.addManualTransaction(
                            merchant: merchant,
                            amountYuan: amount,
                            type: type,
                            categoryId: categoryId,
                            ledgerId: isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
                            account: acc
                        )
                        dismiss()
                    }
                    .disabled((Double(amountText) ?? 0) <= 0)
                }
            }
        }
    }
}
