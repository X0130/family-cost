import SwiftUI

struct AccountsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var showAddAccount = false
    @State private var editingAccount: Account?
    @State private var showAddGoal = false
    @State private var contributingGoal: SavingsGoal?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("家庭共享资产")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Text(MoneyFormat.display(viewModel.sharedTotalCents, hidden: hideAmounts))
                                .font(.title2.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.teal)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("我的私密资产")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Text(MoneyFormat.display(viewModel.privateTotalCents, hidden: hideAmounts))
                                .font(.headline.weight(.semibold).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                    }
                    .padding(.vertical, 4)
                    .animation(.snappy(duration: 0.3), value: viewModel.sharedTotalCents)
                }

                Section {
                    if viewModel.savingsGoals.isEmpty {
                        HStack {
                            Text("创建家庭共同目标（如：年底存款 10 万、换车基金）")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Spacer()
                            Button("新建") {
                                showAddGoal = true
                            }
                            .buttonStyle(.bordered)
                            .tint(.teal)
                        }
                    } else {
                        ForEach(viewModel.savingsGoals) { goal in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(goal.name)
                                            .font(.subheadline.weight(.semibold))
                                        if !goal.deadlineText.isEmpty {
                                            Text("目标时间：\(goal.deadlineText)")
                                                .font(.caption2)
                                                .foregroundStyle(Color.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("+ 存一笔") {
                                        contributingGoal = goal
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                    .tint(.teal)
                                }

                                ProgressView(value: goal.progress)
                                    .tint(goal.progress >= 1.0 ? Color.green : Color.teal)
                                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: goal.progress)

                                HStack {
                                    Text("已存 \(MoneyFormat.display(goal.currentCents, hidden: hideAmounts))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.teal)
                                    Spacer()
                                    Text("目标 \(MoneyFormat.display(goal.targetCents, hidden: hideAmounts)) · \(Int(goal.progress * 100))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                            .contextMenu {
                                Button(role: .destructive) {
                                    viewModel.deleteSavingsGoal(goal)
                                } label: {
                                    Label("删除目标", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("家庭目标存钱罐（双方同步进度）")
                        Spacer()
                        Button("新增目标") {
                            showAddGoal = true
                        }
                        .font(.caption)
                    }
                }

                Section("家庭共享账户（双方同步可见）") {
                    ForEach(viewModel.sharedAccounts) { summary in
                        Button {
                            editingAccount = summary.account
                        } label: {
                            AccountRow(summary: summary, hideAmounts: hideAmounts)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.deleteAccount(summary.account)
                            } label: {
                                Label("删除账户", systemImage: "trash")
                            }
                        }
                    }
                }

                Section("我的私密账户（仅自己可见 · 新尾号自动建卡）") {
                    ForEach(viewModel.privateAccounts) { summary in
                        Button {
                            editingAccount = summary.account
                        } label: {
                            AccountRow(summary: summary, hideAmounts: hideAmounts)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.deleteAccount(summary.account)
                            } label: {
                                Label("删除账户", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .contentMargins(.bottom, 108, for: .scrollContent)
            .navigationTitle("账户")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .refreshable {
                await viewModel.refreshFromCloud()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { hideAmounts.toggle() }
                    } label: {
                        Image(systemName: hideAmounts ? "eye.slash" : "eye")
                    }
                }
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
            .sheet(item: $editingAccount) { acc in
                EditAccountSheet(account: acc)
            }
            .sheet(isPresented: $showAddGoal) {
                AddSavingsGoalSheet()
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $contributingGoal) { goal in
                ContributeGoalSheet(goal: goal)
                    .presentationDetents([.fraction(0.35)])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

private struct AccountRow: View {
    let summary: AccountBalanceSummary
    var hideAmounts: Bool = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(summary.account.name)
                        .font(.subheadline.weight(.medium))
                    if summary.account.scope == .shared {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.teal)
                    } else {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                }
                if !summary.account.matchKeywords.isEmpty {
                    Text("识别词：" + summary.account.matchKeywords.joined(separator: "、"))
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
            }
            Spacer()
            Text(MoneyFormat.display(summary.currentBalanceCents, hidden: hideAmounts))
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
            .ledgerAlert(viewModel)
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
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

private struct AddSavingsGoalSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var targetText = ""
    @State private var initialText = "0"
    @State private var deadlineText = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("目标名称（如：年底存款 10 万、换车基金）", text: $name)
                TextField("目标金额（元）", text: $targetText)
                    .keyboardType(.decimalPad)
                TextField("当前已存（元）", text: $initialText)
                    .keyboardType(.decimalPad)
                TextField("预期达成时间（可选，如：2026年底）", text: $deadlineText)
            }
            .navigationTitle("新建家庭存钱罐")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        viewModel.addSavingsGoal(
                            name: name,
                            targetYuan: Double(targetText) ?? 0,
                            initialYuan: Double(initialText) ?? 0,
                            deadlineText: deadlineText
                        )
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (Double(targetText) ?? 0) <= 0)
                }
            }
        }
    }
}

private struct ContributeGoalSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let goal: SavingsGoal
    @State private var amountText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("存入「\(goal.name)」") {
                    TextField("本次存入金额（元）", text: $amountText)
                        .keyboardType(.decimalPad)
                }
            }
            .navigationTitle("存一笔")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认存入") {
                        viewModel.contributeToSavingsGoal(goal, amountYuan: Double(amountText) ?? 0)
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled((Double(amountText) ?? 0) <= 0)
                }
            }
        }
    }
}


private struct EditAccountSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let account: Account
    @State private var name = ""
    @State private var scope: AccountScope = .private
    @State private var type: AccountType = .debit
    @State private var initialText = ""
    @State private var keywordsText = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("账户名称", text: $name)
                    Picker("可见范围", selection: $scope) {
                        Text("仅自己可见（私密）").tag(AccountScope.private)
                        Text("双方共享（家庭同步）").tag(AccountScope.shared)
                    }
                    Picker("账户类型", selection: $type) {
                        ForEach(AccountType.allCases, id: \.self) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    TextField("期初余额（元）", text: $initialText)
                        .keyboardType(.decimalPad)
                    TextField("自动识别关键词（如 4 位尾号）", text: $keywordsText)
                }

                Section {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("删除账户")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .confirmationDialog("删除账户「\(account.name)」？历史账单记录不会被删除。", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除账户", role: .destructive) {
                    if viewModel.deleteAccount(account) {
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .navigationTitle("编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if viewModel.updateAccount(
                            account,
                            name: name,
                            scope: scope,
                            type: type,
                            initialYuan: Double(initialText) ?? 0,
                            keywordsCSV: keywordsText
                        ) {
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = account.name
                scope = account.scope
                type = account.type
                initialText = String(format: "%.2f", Double(account.initialBalanceCents) / 100.0)
                keywordsText = account.matchKeywords.joined(separator: ",")
            }
        }
    }
}
