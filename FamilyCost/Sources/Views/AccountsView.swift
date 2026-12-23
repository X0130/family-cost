import SwiftUI

struct AccountsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showAddAccount = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("家庭共享资产")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(MoneyFormat.yuan(fromCents: viewModel.sharedTotalCents))
                                .font(.title2.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.teal)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("我的私密资产")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(MoneyFormat.yuan(fromCents: viewModel.privateTotalCents))
                                .font(.headline.weight(.semibold).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                    }
                    .padding(.vertical, 4)
                    .animation(.snappy(duration: 0.3), value: viewModel.sharedTotalCents)
                }

                Section("家庭共享账户（双方同步可见）") {
                    ForEach(viewModel.sharedAccounts) { summary in
                        AccountRow(summary: summary)
                    }
                }

                Section("我的私密账户（仅自己可见）") {
                    ForEach(viewModel.privateAccounts) { summary in
                        AccountRow(summary: summary)
                    }
                }
            }
            .navigationTitle("账户")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await viewModel.refreshFromCloud()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddAccount = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddAccount) {
                AddAccountSheet()
            }
        }
    }
}

private struct AccountRow: View {
    let summary: AccountBalanceSummary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(summary.account.name)
                        .font(.subheadline.weight(.medium))
                    if summary.account.scope == .shared {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                    } else {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if !summary.account.matchKeywords.isEmpty {
                    Text("识别词：" + summary.account.matchKeywords.joined(separator: "、"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(MoneyFormat.yuan(fromCents: summary.currentBalanceCents))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.3), value: summary.currentBalanceCents)
        }
        .padding(.vertical, 2)
    }
}

private struct AddAccountSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var scope: AccountScope = .shared
    @State private var type: AccountType = .sharedPot
    @State private var initialText = ""
    @State private var keywordsText = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("账户名称（如：家庭招行卡）", text: $name)
                Picker("可见范围", selection: $scope) {
                    Text("双方共享").tag(AccountScope.shared)
                    Text("仅自己可见").tag(AccountScope.private)
                }
                Picker("账户类型", selection: $type) {
                    ForEach(AccountType.allCases, id: \.self) { t in
                        Text(t.displayName).tag(t)
                    }
                }
                TextField("期初余额（元）", text: $initialText)
                    .keyboardType(.decimalPad)
                TextField("自动识别关键词（逗号分隔，如 8821,小荷包）", text: $keywordsText)
            }
            .navigationTitle("新增账户")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        viewModel.addAccount(
                            name: name,
                            scope: scope,
                            type: type,
                            initialYuan: Double(initialText) ?? 0,
                            keywordsCSV: keywordsText
                        )
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
