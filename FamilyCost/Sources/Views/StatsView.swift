import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        NavigationStack {
            List {
                Section("分类支出分布") {
                    if categoryTotals.isEmpty {
                        Text("暂无支出数据")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(categoryTotals, id: \.category.id) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label(item.category.name, systemImage: item.category.symbol)
                                        .font(.subheadline)
                                    Spacer()
                                    Text(MoneyFormat.yuan(fromCents: item.cents))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                }
                                ProgressView(value: item.ratio)
                                    .tint(.teal)
                                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: item.ratio)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("成员付款分布（家庭账本透明视图）") {
                    ForEach(memberTotals, id: \.name) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Text(MoneyFormat.yuan(fromCents: item.cents))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                    }
                }
            }
            .navigationTitle("统计")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await viewModel.refreshFromCloud()
            }
        }
    }

    private var categoryTotals: [(category: BillCategory, cents: Int, ratio: Double)] {
        let expenses = viewModel.transactions.filter { $0.type == .expense }
        let total = max(expenses.reduce(0) { $0 + $1.amountCents }, 1)
        let grouped = Dictionary(grouping: expenses, by: \.categoryId)
        return grouped.map { key, list in
            let sum = list.reduce(0) { $0 + $1.amountCents }
            return (BillCategory.find(key), sum, Double(sum) / Double(total))
        }
        .sorted { $0.cents > $1.cents }
    }

    private var memberTotals: [(name: String, cents: Int)] {
        let expenses = viewModel.transactions.filter { $0.type == .expense }
        let grouped = Dictionary(grouping: expenses, by: \.paidByName)
        return grouped.map { ($0.key, $0.value.reduce(0) { $0 + $1.amountCents }) }
            .sorted { $0.cents > $1.cents }
    }
}
