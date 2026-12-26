import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var showAddRecurring = false
    @State private var recordedToast: String?

    var body: some View {
        NavigationStack {
            List {
                Section("所选账本 · 当月收支") {
                    let gross = viewModel.transactions.reduce(0) { $0 + max(0, $1.netCost) }
                    LabeledContent("消费及手续费", value: MoneyFormat.yuan(fromCents: gross))
                    LabeledContent("退款", value: MoneyFormat.yuan(fromCents: gross - viewModel.totalExpenseCents))
                    LabeledContent("净支出", value: MoneyFormat.yuan(fromCents: viewModel.totalExpenseCents))
                    LabeledContent("收入", value: MoneyFormat.yuan(fromCents: viewModel.totalIncomeCents))
                    LabeledContent("结余", value: MoneyFormat.yuan(fromCents: viewModel.totalIncomeCents - viewModel.totalExpenseCents))
                }
                Section("本月家庭财务体检") {
                    let insight = viewModel.familyHealthInsight
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform.path.ecg.rectangle.fill")
                                .foregroundStyle(Color.teal)
                            Text(insight.summaryHeadline)
                                .font(.subheadline.weight(.semibold))
                        }

                        HStack(spacing: 12) {
                            metricChip(
                                title: "每月躺着固定花",
                                value: MoneyFormat.display(insight.fixedMonthlyCents, hidden: hideAmounts),
                                tint: Color.orange
                            )
                            metricChip(
                                title: "剩余日均可用",
                                value: MoneyFormat.display(insight.dailyRemainingCents, hidden: hideAmounts),
                                tint: Color.teal
                            )
                        }

                        if insight.topCategoryCents > 0 {
                            Text("本月最大支出项：\(insight.topCategoryName)（\(MoneyFormat.yuan(fromCents: insight.topCategoryCents))）")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    if viewModel.recurringItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("把房贷、物业、宽带、iCloud、山姆年费放进雷达，一眼看清家里每月固定开销并提前预警扣款。")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            HStack(spacing: 10) {
                                Button("导入常见模板") {
                                    viewModel.importStarterRecurringTemplates()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.teal)

                                Button("手动添加") {
                                    showAddRecurring = true
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(viewModel.recurringItems) { item in
                            let days = item.daysUntilNextDue()
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.medium))
                                        if days <= 3 {
                                            Text(days == 0 ? "今日扣款" : "\(days)天后扣")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(Color.red)
                                        }
                                    }
                                    Text("\(item.cycle.displayName)\(item.billingDay)日 · 折合月均 \(MoneyFormat.yuan(fromCents: item.monthlyEquivalentCents))")
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(MoneyFormat.yuan(fromCents: item.amountCents))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                    Button("入账") {
                                        viewModel.recordRecurringItemNow(item)
                        guard viewModel.problem == nil else { return }
                                        recordedToast = "已将「\(item.name)」记入家庭账本"
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    .tint(.teal)
                                }
                            }
                            .padding(.vertical, 2)
                            .contextMenu {
                                Button(role: .destructive) {
                                    viewModel.deleteRecurringItem(item)
                                } label: {
                                    Label("移除该固定支出", systemImage: "trash")
                                }
                            }
                        }
                    }

                    if let recordedToast {
                        Text(recordedToast)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                } header: {
                    HStack {
                        Text("家庭隐形固定支出 / 订阅雷达")
                        Spacer()
                        Text("月均 \(MoneyFormat.yuan(fromCents: viewModel.monthlyFixedCostCents))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.orange)
                    }
                }

                Section("家庭专项事件账本（跨月汇总）") {
                    if viewModel.eventTagSummaries.isEmpty {
                        Text("记账或编辑账单时打上专项标签（如 #房子装修、#国庆旅游、#宝宝成长），这里会自动跨月汇总总花销。")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(viewModel.eventTagSummaries) { item in
                            HStack {
                                Label("#\(item.tag)", systemImage: "tag.fill")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.teal)
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(MoneyFormat.display(item.totalExpenseCents, hidden: hideAmounts))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                    Text("共 \(item.count) 笔")
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("分类净支出 · 进度按正向消费额计算") {
                    if categoryTotals.isEmpty {
                        Text("暂无支出数据")
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(categoryTotals, id: \.category.id) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label(item.category.name, systemImage: item.category.symbol)
                                        .font(.subheadline)
                                    Spacer()
                                    Text(MoneyFormat.display(item.cents, hidden: hideAmounts))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                }
                                ProgressView(value: item.ratio)
                                    .tint(Color.teal)
                                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: item.ratio)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("所选账本 · 成员净支出") {
                    ForEach(memberTotals, id: \.name) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Text(MoneyFormat.display(item.cents, hidden: hideAmounts))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                    }
                }
            }
            .contentMargins(.bottom, 108, for: .scrollContent)
            .navigationTitle("统计")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddRecurring = true
                    } label: {
                        Image(systemName: "calendar.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showAddRecurring) {
                AddRecurringSheet()
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .refreshable {
                await viewModel.refreshFromCloud()
            }
        }
    }

    private func metricChip(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
    }

    private var categoryTotals: [(category: BillCategory, cents: Int, ratio: Double)] {
        let expenses = viewModel.transactions.filter { $0.netCost != 0 }
        let total = max(expenses.reduce(0) { $0 + max(0, $1.netCost) }, 1)
        let grouped = Dictionary(grouping: expenses, by: \.costCategory)
        return grouped.map { key, list in
            let sum = list.reduce(0) { $0 + $1.netCost }
            return (BillCategory.find(key), sum, Double(max(0,sum)) / Double(total))
        }
        .sorted { $0.cents > $1.cents }
    }

    private var memberTotals: [(name: String, cents: Int)] {
        let expenses = viewModel.transactions.filter { $0.netCost != 0 }
        let grouped = Dictionary(grouping: expenses, by: \.paidByName)
        return grouped.map { ($0.key, $0.value.reduce(0) { $0 + $1.netCost }) }
            .sorted { $0.cents > $1.cents }
    }
}

private struct AddRecurringSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var amountText = ""
    @State private var cycle: RecurringCycle = .monthly
    @State private var billingDay = 10
    @State private var categoryId = "utilities"

    var body: some View {
        NavigationStack {
            Form {
                TextField("项目名称（如：房贷、车险、山姆年费）", text: $name)
                TextField("金额（元）", text: $amountText)
                    .keyboardType(.decimalPad)
                Picker("扣款周期", selection: $cycle) {
                    ForEach(RecurringCycle.allCases, id: \.self) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                Stepper("扣款日：每月 \(billingDay) 日", value: $billingDay, in: 1...28)
                Picker("分类", selection: $categoryId) {
                    ForEach(BillCategory.all.filter { $0.type == .expense }) { cat in
                        Text(cat.name).tag(cat.id)
                    }
                }
            }
            .navigationTitle("新增固定支出 / 订阅")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        viewModel.addRecurringItem(
                            name: name,
                            amountYuan: Double(amountText) ?? 0,
                            cycle: cycle,
                            billingDay: billingDay,
                            categoryId: categoryId
                        )
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (Double(amountText) ?? 0) <= 0)
                }
            }
        }
    }
}
