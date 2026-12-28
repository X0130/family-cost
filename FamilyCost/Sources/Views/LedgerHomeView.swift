import SwiftUI

private enum SearchRange: String, CaseIterable {
    case month = "所选月", quarter = "近三个月", year = "今年", all = "全部时间"

    func interval(ending date: Date) -> DateInterval? {
        let calendar = Calendar.current
        switch self {
        case .month: return calendar.dateInterval(of: .month, for: date)
        case .quarter:
            guard let current = calendar.dateInterval(of: .month, for: Date()),
                  let start = calendar.date(byAdding: .month, value: -2, to: current.start) else { return nil }
            return DateInterval(start: start, end: current.end)
        case .year: return calendar.dateInterval(of: .year, for: Date())
        case .all: return nil
        }
    }
}

struct LedgerHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var searchText = ""
    @State private var filterCategoryId = ""
    @State private var filterMemberName = ""
    @State private var range = SearchRange.month
    @State private var history: [TransactionRecord] = []
    @State private var loadedHistoryKey = ""
    private var historyKey: String { "\(range.rawValue)-\(viewModel.scope.rawValue)" }
    @State private var detail: TransactionRecord?
    @State private var editing: TransactionRecord?
    @State private var moveCandidate: TransactionRecord?
    @State private var showPendingReview = false

    private var filtering: Bool {
        !filterCategoryId.isEmpty || !filterMemberName.isEmpty || !searchText.isEmpty || range != .month
    }

    private var source: [TransactionRecord] {
        if range == .month { return viewModel.transactions }
        return loadedHistoryKey == historyKey ? history : []
    }

    private var results: [TransactionRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.filter { tx in
            if !filterCategoryId.isEmpty && tx.categoryId != filterCategoryId { return false }
            if !filterMemberName.isEmpty && tx.paidByName != filterMemberName { return false }
            if query.isEmpty { return true }
            return [tx.merchant, tx.note, tx.eventTag, tx.paymentLabel, BillCategory.find(tx.categoryId).name]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerScopePicker().padding(.horizontal).padding(.bottom, 6)
                ledger
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("账单")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索商户、备注或标签")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filters }
                ToolbarItem(placement: .principal) {
                    if range == .month { LedgerMonthPicker() }
                    else { Button(range.rawValue) { range = .month } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { hideAmounts.toggle() } label: {
                        Image(systemName: hideAmounts ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
                }
            }
            .ledgerMoveDialog($moveCandidate)
            .sheet(item: $detail) { TransactionDetail(tx: $0) }
            .sheet(item: $editing) { EditTransactionSheet(tx: $0) }
            .sheet(isPresented: $showPendingReview) {
                PendingReviewSheet()
                    .presentationDetents([.medium, .large])
            }
            .sensoryFeedback(.selection, trigger: viewModel.scope)
            .sensoryFeedback(.selection, trigger: viewModel.selectedMonth)
            .onChange(of: viewModel.scope) { filterMemberName = "" }
            .task(id: "\(range.rawValue)-\(viewModel.scope.rawValue)-\(viewModel.dataRevision)") {
                guard range != .month else { history = []; loadedHistoryKey = ""; return }
                let interval = range.interval(ending: viewModel.selectedMonth)
                let scope = viewModel.scope
                let key = historyKey
                do {
                    let records = try await Task.detached(priority: .userInitiated) {
                        try DatabaseManager.shared.fetchTransactions(scope: scope, interval: interval)
                    }.value
                    if !Task.isCancelled && key == historyKey {
                        history = records
                        loadedHistoryKey = key
                    }
                } catch {
                    if !Task.isCancelled && key == historyKey {
                        history = []
                        loadedHistoryKey = key
                        viewModel.problem = error.localizedDescription
                    }
                }
            }
        }
    }

    private var filters: some View {
        Menu {
            Picker("时间", selection: $range) {
                ForEach(SearchRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("分类", selection: $filterCategoryId) {
                Text("全部分类").tag("")
                ForEach(BillCategory.all) { Label($0.name, systemImage: $0.symbol).tag($0.id) }
            }
            .pickerStyle(.menu)
            Picker("付款人", selection: $filterMemberName) {
                Text("所有人").tag("")
                ForEach(Set(source.map(\.paidByName)).sorted(), id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            if filtering { Button("清除筛选", action: clearFilters) }
        } label: {
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("筛选账单")
    }

    private func clearFilters() {
        filterCategoryId = ""
        filterMemberName = ""
        searchText = ""
        range = .month
    }

    private var ledger: some View {
        let rows = results
        let days = Dictionary(grouping: rows) { Calendar.current.startOfDay(for: $0.occurredDate) }
        return List {
            Section {
                summary(rows)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(TabSwipeArea())
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            if !filtering && !viewModel.pendingReviewTransactions.isEmpty {
                Button { showPendingReview = true } label: {
                    HStack {
                        Label("\(viewModel.pendingReviewTransactions.count) 笔待确认 · 全部月份", systemImage: "tray.full.fill")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if range != .month && loadedHistoryKey != historyKey {
                ProgressView("正在查找账单…").frame(maxWidth: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label(filtering ? "没有匹配的账单" : "本月还没有账单", systemImage: filtering ? "magnifyingglass" : "receipt")
                } description: {
                    Text(filtering ? "试试其他关键词或扩大时间范围" : "点下方加号记一笔")
                } actions: {
                    if filtering { Button("清除筛选", action: clearFilters) }
                }
                .listRowBackground(Color.clear)
            }

            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                let items = days[day] ?? []
                Section {
                    ForEach(items) { tx in row(tx) }
                } header: {
                    HStack {
                        Text(day.formatted(.dateTime.year().month().day().weekday()))
                        Spacer()
                        let net = items.reduce(0) { $0 + $1.netCost }
                        if net != 0 { Text("净支出 \(money(net))").monospacedDigit() }
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .contentMargins(.top, 8, for: .scrollContent)
        .refreshable { await viewModel.refreshFromCloud() }
    }

    private func money(_ cents: Int) -> String {
        MoneyFormat.display(cents, hidden: hideAmounts)
    }

    private func summary(_ rows: [TransactionRecord]) -> some View {
        let expense = rows.reduce(0) { $0 + $1.netCost }
        let income = rows.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
        let budget = viewModel.familyBudgetCents
        return VStack(alignment: .leading, spacing: 9) {
            if filtering {
                HStack {
                    Text([range.rawValue, BillCategory.all.first { $0.id == filterCategoryId }?.name ?? "",
                          filterMemberName].filter { !$0.isEmpty }.joined(separator: " · "))
                    Spacer()
                    Button("清除", action: clearFilters).buttonStyle(.borderless)
                }
                .font(.subheadline)
            }
            Text(filtering ? "\(rows.count) 笔 · 净支出" : "月净支出").font(.subheadline).foregroundStyle(.secondary)
            Text(money(expense))
                .font(.largeTitle.bold().monospacedDigit())
                .minimumScaleFactor(0.55).lineLimit(1)
                .contentTransition(.numericText())
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    Text("收入 \(money(income))")
                    Text("结余 \(money(income - expense))")
                }
                VStack(alignment: .leading) {
                    Text("收入 \(money(income))")
                    Text("结余 \(money(income - expense))")
                }
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            if !filtering && viewModel.scope == .family && budget > 0 {
                Text(expense > budget ? "超出预算 \(money(expense - budget))" : "预算剩余 \(money(budget - expense))")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(expense > budget ? Color.red : Color.secondary)
                if !hideAmounts {
                    ProgressView(value: min(1, max(0, Double(expense) / Double(budget))))
                        .tint(expense > budget ? .red : .teal)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func row(_ tx: TransactionRecord) -> some View {
        Button { detail = tx } label: { TransactionRow(tx: tx) }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading, allowsFullSwipe: false) { moveButton(tx) }
            .billSwipeActions(tx, editing: $editing, model: viewModel)
            .contextMenu {
                Button { editing = tx } label: { Label("编辑", systemImage: "pencil") }
                moveButton(tx)
                Button(role: .destructive) { viewModel.deleteTransaction(tx) } label: {
                    Label("删除", systemImage: "trash")
                }
            }
    }

    private func moveButton(_ tx: TransactionRecord) -> some View {
        Button { moveCandidate = tx } label: {
            Label(tx.isFamilyBill ? "转入个人" : "转入家庭", systemImage: "arrow.left.arrow.right")
        }
        .tint(.teal)
    }
}

private struct MoveLedgerDialog: ViewModifier {
    @Binding var transaction: TransactionRecord?
    @EnvironmentObject private var model: AppViewModel

    func body(content: Content) -> some View {
        content.confirmationDialog("切换账本", isPresented: Binding(
            get: { transaction != nil }, set: { if !$0 { transaction = nil } }
        ), titleVisibility: .visible, presenting: transaction) { tx in
            Button(tx.isFamilyBill ? "转入个人账本" : "转入家庭账本") { model.toggleLedger(for: tx) }
            Button("取消", role: .cancel) {}
        } message: { tx in
            Text(tx.isFamilyBill ? "同步后，家庭成员将看不到这笔账单。" : "家庭成员将看到商户、金额、备注和标签。私密卡信息仅自己可见。")
        }
    }
}

private extension View {
    func ledgerMoveDialog(_ transaction: Binding<TransactionRecord?>) -> some View {
        modifier(MoveLedgerDialog(transaction: transaction))
    }
}

extension TransactionRecord {
    var isFamilyBill: Bool { ledgerId == DatabaseManager.familyLedgerID }

    func amountLabel(hidden: Bool) -> String {
        if hidden { return "¥****" }
        switch type {
        case .expense: return "-\(formattedAmount)"
        case .transfer: return "⇄ \(formattedAmount)"
        case .income, .refund: return "+\(formattedAmount)"
        }
    }
}

struct TransactionRow: View {
    let tx: TransactionRecord
    @AppStorage("fc_hide_amounts") private var hidden = false

    var body: some View {
        let category = BillCategory.find(tx.categoryId)
        HStack(spacing: 12) {
            Image(systemName: category.symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(width: 38, height: 38)
                .background(Color.teal.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tx.merchant).font(.body.weight(.medium)).lineLimit(1)
                    if tx.needsReview { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityLabel("待确认") }
                }
                Text("\(tx.type == .refund ? "退款 · " : "")\(category.name) · \(tx.isFamilyBill ? "家庭 · " + tx.paidByName : "个人")")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Text(tx.amountLabel(hidden: hidden))
                .font(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(tx.type == .income ? Color.green : tx.type == .refund ? Color.teal : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct PendingReviewSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var moveCandidate: TransactionRecord?
    @State private var editing: TransactionRecord?
    @State private var reviews = 0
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
                                Text(tx.amountLabel(hidden: hideAmounts))
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                            }
                            Text("\(BillCategory.find(tx.categoryId).name) · \(tx.paymentLabel) · \(isFamily ? "家庭账本" : "个人账本")")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Text(tx.occurredDate.formatted()).font(.caption2)
                            if let id = tx.duplicateOf {
                                Text("疑似重复，暂未计入。确认保留两笔，或删除本笔。").foregroundStyle(.orange)
                                if let old = viewModel.allMonthTransactions.first(where: { $0.id == id }) {
                                    Text("已有：\(old.merchant) · \(old.amountLabel(hidden: hideAmounts)) · \(old.occurredDate.formatted())").font(.caption)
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
                                    reviews += 1
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.teal)
                                .font(.caption.weight(.semibold))

                                Button(isFamily ? "切至个人" : "转入家庭") {
                                    moveCandidate = tx
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))

                                Spacer()

                                Button(role: .destructive) {
                                    viewModel.deleteTransaction(tx)
                                    reviews += 1
                                } label: {
                                    if tx.duplicateOf == nil {
                                        Image(systemName: "trash").accessibilityLabel("删除账单")
                                    } else {
                                        Text("仅留原单")
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .billSwipeActions(tx, editing: $editing, model: viewModel)
                    }
                }
            }
            .sensoryFeedback(.success, trigger: reviews)
            .sheet(item: $editing) { EditTransactionSheet(tx: $0) }
            .ledgerMoveDialog($moveCandidate)
            .safeAreaInset(edge: .bottom) {
                if let message = viewModel.undoToastMessage { UndoBanner(message: message).padding(.horizontal) }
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
