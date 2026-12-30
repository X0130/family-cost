import SwiftUI

struct AccountsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    private enum NewAccount: String, Identifiable {
        case blank, pocket, personal
        var id: String { rawValue }
    }
    @State private var newAccount: NewAccount?
    @State private var editingAccount: Account?
    @State private var deletingAccount: Account?
    @AppStorage("wallet.tint.revision") private var tintRevision = 0
    @State private var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    let active: Bool
    @Environment(\.scenePhase) private var phase
    @Namespace private var cards
    @State private var stacked = true
    @State private var expanded = Set<String>()
    @StateObject private var quotes = WalletQuotes()
    @AppStorage("fc15_market_auto") private var auto = true
    @AppStorage("fc15_holdings") private var data = Data()
    private var family: Bool { viewModel.scope != .personal }
    private var personal: Bool { viewModel.scope != .family }
    @State private var addInvestment = false
    @State private var savedInvestment = false
    private var portfolio: PortfolioRows {
        PortfolioRows(scope:viewModel.scope,privateData:data,goals:viewModel.savingsGoals)
    }
    private var goals: [SavingsGoal] {
        let shared = family ? viewModel.savingsGoals.filter { !$0.id.hasPrefix("wish_") && !$0.isPosition } : []
        return shared + (personal ? viewModel.personalGoals : [])
    }
    private var goalHeading: String {
        viewModel.scope == .family ? "家庭存钱目标" : viewModel.scope == .personal ? "我的存钱目标" : "存钱目标"
    }
    private var trackQuotes: Bool {
        active && phase == .active && auto &&
        (portfolio.items.contains { $0.kind != .other } == true || showingMarkets)
    }
    @State private var showingMarkets = false
    private var balances: some View {
        let items = portfolio.items
        let totals = HoldingTotals(items.map { $0.value(quotes.book) })
        let warnings = portfolio.incomplete || totals.missing ? "部分持仓暂未计入净资产" : ""
        return BalanceSummary(accounts:viewModel.visibleAccounts,hidden:hideAmounts,title:"净资产",
                              investments:totals.included,quoteNote:warnings)
    }
    @State private var showingAccount: Account?
    @State private var showAddGoal = false
    @State private var contributingGoal: SavingsGoal?
    @State private var wide = false
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var accountHeader: some View {
        let columns = wide && dynamicType <= .xLarge
        let layout = columns ? AnyLayout(HStackLayout(spacing:22)) : AnyLayout(VStackLayout(alignment:.leading,spacing:10))
        return layout {
            HStack(alignment:.top) {
                balances
                Spacer(minLength:0)
                Button { hideAmounts.toggle() } label: {
                    Image(systemName:hideAmounts ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
            }.frame(maxWidth:.infinity)
            Divider()
            InvestmentLink(portfolio:portfolio,showing:$showingMarkets,quotes:quotes)
                .frame(maxWidth:.infinity)
        }.padding(.vertical,3).modifier(TabSwipeArea())
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    accountHeader
                    if !quotes.feedback.isEmpty { Text(quotes.feedback).font(.caption).foregroundStyle(.secondary) }
                }
                if family { accountSection(shared:true,summaries:viewModel.sharedAccounts) }
                if personal { accountSection(shared:false,summaries:viewModel.privateAccounts) }
                if !hideAmounts && family && !viewModel.sharedAccounts.isEmpty {
                    SharedHistory()
                }
                let archived = viewModel.archivedAccounts.filter { viewModel.scope.includes($0.account.scope) }
                if !archived.isEmpty {
                    DisclosureGroup("已归档账户") {
                        ForEach(archived) { summary in
                            HStack {
                                WalletMark(account:summary.account)
                                Text(summary.account.name)
                                Spacer()
                                Button("恢复") {
                                    WalletPrefs.setArchived(false, id: summary.id)
                                    viewModel.reload()
                                }.buttonStyle(.bordered)
                            }
                            .accountActions(summary.account,edit:$editingAccount,remove:$deletingAccount)
                        }
                    }
                }

                Section {
                        Button { showAddGoal = true } label: {
                            Label("新建存钱目标",systemImage:"plus.circle")
                                .font(.body.weight(.medium)).foregroundStyle(.primary)
                                .frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        ForEach(goals) { goal in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(viewModel.scope == .all ? (goal.isLocalGoal ? "我的 · " : "家庭 · ") + goal.name : goal.name)
                                            .font(.subheadline.weight(.semibold))
                                        if !goal.deadlineText.isEmpty {
                                            Text("目标时间：\(goal.deadlineText)")
                                                .font(.caption2)
                                                .foregroundStyle(Color.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("存一笔") {
                                        contributingGoal = goal
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                                }

                                if !hideAmounts { ProgressView(value: goal.progress)
                                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: goal.progress) }

                                HStack {
                                    Text("已存 \(MoneyFormat.display(goal.currentCents, hidden: hideAmounts))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(hideAmounts ? "目标 ¥****" : "目标 \(MoneyFormat.display(goal.targetCents, hidden: false)) · \(Int(goal.progress * 100))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.secondary)
                                }
                                if !hideAmounts && goal.targetCents > goal.currentCents {
                                    Text("还差 " + MoneyFormat.yuan(fromCents:goal.targetCents - goal.currentCents))
                                        .font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(.tint)
                                }
                                if goal.progress >= 1 && !hideAmounts {
                                    Label("目标达成",systemImage:"checkmark.seal.fill").foregroundStyle(.tint)
                                        .transition(.scale.combined(with:.opacity))
                                }
                                if !goal.isLocalGoal { DepositShares(goal: goal, hidden: hideAmounts) }
                            }
                            .sensoryFeedback(.success,trigger:goal.progress >= 1) { _,value in value }
                            .animation(.spring(duration:0.45),value:goal.progress >= 1)
                            .padding(.vertical, 4)
                            .contextMenu {
                                Button(role: .destructive) {
                                    viewModel.deleteSavingsGoal(goal)
                                } label: {
                                    Label("删除目标", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        if !goals.isEmpty { Text(goalHeading) }
                    }
            }
            .listSectionSpacing(14)
            .contentMargins(.top,8,for:.scrollContent)
            .modifier(LedgerWidth())
            .onGeometryChange(for:Bool.self) { $0.size.width >= 790 } action: { wide = $0 }
            .contentMargins(.bottom,96,for:.scrollContent)
            .navigationTitle("账户")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .refreshable {
                if portfolio.items.contains(where:{ $0.kind != .other }) == true { await quotes.refresh(manual:true) }
                await viewModel.refreshFromCloud()
            }
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { HomeScopeMenu() }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { newAccount = .blank } label: { Label("新建账户",systemImage:"creditcard") }
                        Button { newAccount = .pocket } label: { Label("支付宝小荷包",systemImage:"bag.fill") }
                        Button { addInvestment = true } label: { Label("添加理财持仓",systemImage:"chart.line.uptrend.xyaxis") }
                        Button { showAddGoal = true } label: { Label("新建存钱目标",systemImage:"target") }
                        Menu("账户显示方式") {
                            Button("卡片") { compact = false; stacked = false }
                            Button("堆叠") { expanded.removeAll(); compact = false; stacked = true }
                            Button("列表") { compact = true; stacked = false }
                        }
                    } label: { Image(systemName:"plus").foregroundStyle(.primary) }
                        .tint(.primary).accessibilityLabel("新建账户、持仓或目标")
                }
                ToolbarItem(placement:.topBarTrailing) { ProfileButton() }
            }
            .animation(reduced ? nil : .snappy, value: stacked)
            .sensoryFeedback(.selection, trigger: stacked)
            .sensoryFeedback(.selection, trigger: expanded)
            .sheet(isPresented:$addInvestment,onDismiss:{
                if savedInvestment { savedInvestment = false; showingMarkets = true }
            }) {
                HoldingEditor(onSaved:{ savedInvestment = true })
            }
            .navigationDestination(isPresented:$showingMarkets) { InvestmentPage(quotes:quotes) }
            .sheet(item:$newAccount) { preset in
                AddAccountSheet(scope:viewModel.scope == .personal || preset == .personal ? .private : .shared,pocket:preset == .pocket)
            }
            .sheet(item:$editingAccount) { account in EditAccountSheet(account:account) }
            .confirmationDialog(deletingAccount?.deletePrompt ?? "删除账户？",
                isPresented:Binding(get:{ deletingAccount != nil },set:{ if !$0 { deletingAccount = nil } }),
                titleVisibility:.visible,presenting:deletingAccount) { account in
                Button("删除账户",role:.destructive) { viewModel.deleteAccount(account) }
                Button("取消",role:.cancel) {}
            }
            .navigationDestination(item: $showingAccount) { acc in
                if reduced { AccountDetails(accountID:acc.id) }
                else { AccountDetails(accountID:acc.id).navigationTransition(.zoom(sourceID:acc.id,in:cards)) }
            }
            .sheet(isPresented: $showAddGoal) {
                AddSavingsGoalSheet()
                    .presentationDetents([.medium,.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $contributingGoal) { goal in
                ContributeGoalSheet(goal: goal)
                    .presentationDetents([.medium,.large])
                    .presentationDragIndicator(.visible)
            }
        }
        .onChange(of:QuoteSample.capture(portfolio.rows,book:quotes.book,active:active && phase == .active),initial:true) {
            guard active && phase == .active else { return }
            quotes.observe(portfolio.rows,scope:viewModel.scope,complete:!portfolio.incomplete)
            WidgetSnapshot.refresh(scope:viewModel.scope)
        }
        .task(id:trackQuotes) {
            guard trackQuotes else { return }
            while !Task.isCancelled {
                await quotes.refresh()
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
    }

    private func accountSection(shared:Bool,summaries:[AccountBalanceSummary]) -> some View {
        let title = shared ? (viewModel.scope == .all ? "家庭共享账户" : "共享账户") : "个人账户"
        let canFold = stacked && !compact && summaries.count > 1
        let folded = canFold && !expanded.contains(title)
        return Section {
            if summaries.isEmpty {
                Button { newAccount = shared ? .blank : .personal } label: {
                    Label("添加账户",systemImage:"plus.circle").foregroundStyle(.primary)
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(summaries) { item in
                Button { showingAccount = item.account } label: {
                    if folded {
                        WalletStackRow(summary:item,hidden:hideAmounts,first:item.id == summaries.first?.id)
                            .id(tintRevision)
                    } else {
                        AccountRow(summary:item,compact:compact,hideAmounts:hideAmounts)
                            .id(tintRevision)
                            .frame(maxWidth:.infinity).contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .animation(reduced ? nil : .spring(duration:0.35,bounce:0.12)
                    .delay(Double(min(summaries.firstIndex(where:{ $0.id == item.id }) ?? 0,5)) * 0.022),value:folded)
                .matchedTransitionSource(id:item.id,in:cards)
                .listRowBackground(compact || folded ? Color(.secondarySystemGroupedBackground) : Color.clear)
                .listRowInsets(compact ? EdgeInsets(top:14,leading:16,bottom:14,trailing:16)
                    : folded ? EdgeInsets() : EdgeInsets(top:4,leading:0,bottom:4,trailing:0))
                .listRowSeparator(compact ? .visible : .hidden)
                .accessibilityHint("轻点查看，左滑编辑或删除，长按拖动排序")
                .accountActions(item.account,edit:$editingAccount,remove:$deletingAccount)
            }
            .onMove { from, to in
                WalletPrefs.order(summaries,source:from,destination:to)
                viewModel.reload()
            }
        } header: {
            if canFold {
                Button { setExpanded(folded,title:title) } label: {
                    HStack {
                        Text(title).font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName:folded ? "chevron.down" : "chevron.up").font(.footnote.weight(.semibold))
                    }.foregroundStyle(.secondary).frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityLabel((folded ? "展开" : "收起") + title)
                .simultaneousGesture(DragGesture(minimumDistance:18).onEnded { gesture in
                    let d = gesture.translation
                    if abs(d.height) > abs(d.width), abs(d.height) > 28 { setExpanded(d.height < 0,title:title) }
                })
            } else { Text(title) }
        }
    }
    private func setExpanded(_ value:Bool,title:String) {
        withAnimation(reduced ? nil : .spring(duration:0.36,bounce:0.12)) {
            if value { expanded.insert(title) } else { expanded.remove(title) }
        }
    }

}

private struct WalletMark: View {
    let account: Account
    @ScaledMetric(relativeTo:.body) private var size:CGFloat = 32
    var body: some View {
        let custom = WalletColor.selected(account.id)
        Image(systemName:account.walletSymbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(custom == nil ? Color.primary.opacity(0.78) : .white)
            .frame(width:size,height:size)
            .background(custom ?? Color(.tertiarySystemFill),in:Circle())
            .accessibilityHidden(true)
    }
}

private struct WalletStackRow: View {
    let summary: AccountBalanceSummary
    let hidden: Bool
    let first: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let narrow = typeSize.isAccessibilitySize
        let layout = narrow ? AnyLayout(VStackLayout(alignment:.leading,spacing:5)) : AnyLayout(HStackLayout(spacing:12))
        layout {
            HStack(spacing:10) {
                WalletMark(account:summary.account)
                Text(summary.account.name).font(.body.weight(.medium))
                    .lineLimit(narrow ? 2 : 1).minimumScaleFactor(0.83)
            }
            if !narrow { Spacer(minLength:0) }
            PeekMoney(cents:summary.currentBalanceCents,hidden:hidden)
                .font(.body.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.64)
                .foregroundStyle(summary.currentBalanceCents == 0 && !hidden ? Color.secondary : Color.primary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal,16).padding(.vertical,13)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background {
            let edge = UnevenRoundedRectangle(topLeadingRadius:16,topTrailingRadius:16)
            edge.fill(Color(.secondarySystemGroupedBackground))
                .shadow(color:.black.opacity(first ? 0 : 0.09),radius:5,y:-2)
                .overlay {
                    if !first {
                        edge.strokeBorder(Color(.separator).opacity(0.55),lineWidth:0.6)
                            .mask(alignment:.top) { Rectangle().frame(height:16) }
                    }
                }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children:.combine)
    }
}

private extension Account {
    var deletePrompt: String {
        "删除账户「" + name + "」？" + (scope == .shared ? "家人的共享账户列表也会更新。" : "") + "历史账单会保留。"
    }
}

private extension View {
    func accountActions(_ account:Account,edit:Binding<Account?>,remove:Binding<Account?>) -> some View {
        swipeActions(edge:.trailing,allowsFullSwipe:false) {
            Button(role:.destructive) { remove.wrappedValue = account } label: {
                Label("删除",systemImage:"trash").labelStyle(.iconOnly)
            }.tint(.red).accessibilityLabel("删除" + account.name)
            Button { edit.wrappedValue = account } label: {
                Label("编辑",systemImage:"pencil").labelStyle(.iconOnly)
            }.tint(.gray).accessibilityLabel("编辑" + account.name)
        }
    }
}

private struct AccountRow: View {
    let summary: AccountBalanceSummary
    let compact: Bool
    let hideAmounts: Bool
    var body: some View {
        let account = summary.account
        if compact {
            HStack(spacing:10) {
                WalletMark(account:account)
                Text(account.name).lineLimit(2)
                Spacer(minLength:2)
                PeekMoney(cents:summary.currentBalanceCents,hidden:hideAmounts)
                    .font(.body.weight(.medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.64)
                Image(systemName:"chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
            }
        } else {
            VStack(alignment:.leading,spacing:14) {
                HStack(spacing:10) {
                    WalletMark(account:account)
                    Text(account.name).font(.body.weight(.medium)).lineLimit(2)
                    Spacer(minLength:4)
                    if account.typeLabel != account.name {
                        Text(account.typeLabel).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                PeekMoney(cents:summary.currentBalanceCents,hidden:hideAmounts)
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:18,style:.continuous))
        }
    }
}

private struct AccountDetails: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    let accountID: String
    @State private var transactions: [TransactionRecord] = []
    @State private var edit = false
    @AppStorage("wallet.tint.revision") private var tintRevision = 0
    @State private var archive = false
    @State private var selection: String?
    @State private var detail: TransactionRecord?
    @State private var editingBill: TransactionRecord?

    private var summary: AccountBalanceSummary? { model.visibleAccounts.first { $0.id == accountID } }

    // Mirror the ledger's balance calculation, including both sides of transfers.
    private func delta(_ tx: TransactionRecord) -> Int {
        if tx.type == .transfer && tx.targetAccountId == accountID { return tx.amountCents }
        return tx.type == .expense || tx.type == .transfer ? -tx.amountCents - tx.feeCents : tx.amountCents
    }

    private func balances(_ balance: Int) -> [MonthlyValue] {
        let changes = MonthlyValue.series(ending: Date(), rows: transactions, amount: delta)
        var remaining = balance
        let reversed = changes.reversed().map { change in
            defer { remaining -= change.cents }
            return MonthlyValue(date: change.date, cents: remaining)
        }
        return Array(reversed.reversed())
    }

    var body: some View {
        List {
            if let summary {
                Section {
                    AccountRow(summary: summary, compact: false, hideAmounts: hidden)
                        .id(tintRevision)
                        .listRowInsets(EdgeInsets())
                    let month = transactions.filter { Calendar.current.isDate($0.occurredDate, equalTo: Date(), toGranularity: .month) }
                    let amounts = month.map(delta)
                    LabeledContent("本月流入", value: MoneyFormat.display(amounts.filter { $0 > 0 }.reduce(0, +), hidden: hidden))
                    LabeledContent("本月流出", value: MoneyFormat.display(-amounts.filter { $0 < 0 }.reduce(0, +), hidden: hidden))
                }
                if !hidden && !transactions.isEmpty {
                    Section("近六个月余额") {
                        MonthlyChart(values: balances(summary.currentBalanceCents), selection: $selection)
                    }
                }
                Section {
                    if !hidden {
                        NavigationLink("校准余额") { CalibrateBalance(summary: summary) }
                    }
                    if summary.account.type == .credit {
                        NavigationLink("账单日与还款提醒") { CardDates(account: summary.account) }
                    }
                    Button("归档账户") { archive = true }
                }
                Section("账户流水") {
                    if transactions.isEmpty { Text("暂无流水").foregroundStyle(.secondary) }
                    ForEach(transactions) { tx in
                        Button { detail = tx } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                TransactionRow(tx: tx)
                                HStack {
                                    Text(tx.occurredDate.formatted(date: .abbreviated, time: .shortened))
                                    if tx.type == .transfer {
                                        Text(tx.targetAccountId == accountID ? "转入" : "转出")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .billSwipeActions(tx, editing: $editingBill, model: model)
                    }
                }
            }
        }
        .confirmationDialog("仅在本机隐藏账户，停止自动匹配并移出资产总计。保留历史流水。", isPresented: $archive, titleVisibility: .visible) {
            Button("归档") {
                WalletPrefs.setArchived(true, id: accountID)
                model.reload()
                dismiss()
            }
        }
        .modifier(LedgerWidth())
        .navigationTitle("账户详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("编辑") { edit = true } }
        }
        .safeAreaInset(edge:.top,spacing:0) {
            Button { dismiss() } label: {
                Capsule().fill(.secondary.opacity(0.4)).frame(width:42,height:5)
                    .frame(maxWidth:.infinity,minHeight:30).contentShape(Rectangle())
            }.accessibilityLabel("收起卡片")
            .simultaneousGesture(DragGesture(minimumDistance:12).onEnded { gesture in
                if gesture.translation.height > max(28,abs(gesture.translation.width)) { dismiss() }
            })
        }
        .sheet(isPresented: $edit, onDismiss: { if summary == nil { dismiss() } }) {
            if let summary { EditAccountSheet(account: summary.account) }
        }
        .sheet(item: $detail) { BillPager($0,in:transactions) }
        .sheet(item: $editingBill) { EditTransactionSheet(tx: $0) }
        .task(id: model.dataRevision) {
            do {
                let id = accountID
                let ledger = model.scope
                let rows = try await Task.detached(priority: .userInitiated) {
                    try DatabaseManager.shared.fetchTransactions(scope: ledger, accountID: id)
                }.value
                if !Task.isCancelled { transactions = rows }
            } catch { model.problem = error.localizedDescription }
        }
    }
}

private func openingBalance(_ text: String) -> Double? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
    let negative = value.hasPrefix("-")
    guard let cents = MoneyFormat.parse(negative ? String(value.dropFirst()) : value) else { return nil }
    return Double(negative ? -cents : cents) / 100
}

// The preset uses existing account types so older devices can still sync it.
private enum AccountChoice: Hashable {
    case standard(AccountType), pocket

    func storedType(_ scope: AccountScope) -> AccountType {
        switch self {
        case .standard(let type): return type
        case .pocket: return scope == .shared ? .sharedPot : .wallet
        }
    }
}

private struct AccountChoicePicker: View {
    @Binding var choice: AccountChoice
    @Binding var name: String
    @Binding var keywords: String

    var body: some View {
        Picker("账户类型",selection:Binding(get:{ choice },set:{ next in
            if next == .pocket {
                if name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { name = Account.pocketName }
                if !keywords.contains(Account.pocketKeyword) {
                    keywords = keywords.isEmpty ? Account.pocketKeyword : Account.pocketKeyword + "," + keywords
                }
            } else if choice == .pocket {
                if name == Account.pocketName { name = "" }
                if keywords == Account.pocketKeyword { keywords = "" }
                else if keywords.hasPrefix(Account.pocketKeyword + ",") { keywords.removeFirst(Account.pocketKeyword.count + 1) }
            }
            choice = next
        })) {
            ForEach(AccountType.allCases,id:\.self) { type in
                Text(type.displayName).tag(AccountChoice.standard(type))
            }
            Label(Account.pocketName,systemImage:"bag.fill").tag(AccountChoice.pocket)
        }
    }
}

private struct AddAccountSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var scope: AccountScope = .shared
    @State private var choice: AccountChoice
    init(scope:AccountScope,pocket:Bool) {
        _scope = State(initialValue:scope)
        _choice = State(initialValue:pocket ? .pocket : .standard(scope == .private ? .debit : .sharedPot))
        _name = State(initialValue:pocket ? Account.pocketName : "")
        _keywordsText = State(initialValue:pocket ? Account.pocketKeyword : "")
    }
    @State private var initialText = ""
    @State private var keywordsText = ""
    @State private var tint = ""

    var body: some View {
        NavigationStack {
            Form {
                if choice != .pocket {
                    Button {
                        choice = .pocket
                        if name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { name = Account.pocketName }
                    } label: {
                        Label("支付宝小荷包",systemImage:"bag.fill").foregroundStyle(.primary)
                    }.accessibilityHint("使用小荷包预设")
                }
                TextField("账户名称", text: $name)
                if viewModel.scope == .all {
                Picker("可见范围", selection: $scope) {
                    Text("双方共享").tag(AccountScope.shared)
                    Text("仅自己可见").tag(AccountScope.private)
                }
                } else { LabeledContent("账本",value:viewModel.scope.rawValue) }
                AccountChoicePicker(choice:$choice,name:$name,keywords:$keywordsText)
                TextField("期初余额（元）", text: $initialText)
                    .keyboardType(.decimalPad)
                if choice == .pocket {
                    Text("手动记录余额，不会连接支付宝。付款方式写明「小荷包」时才匹配此账户。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    TextField("自动识别关键词（逗号分隔，如 8821,小荷包）", text: $keywordsText)
                }
                WalletColorPicker(selection:$tint)
            }
            .navigationTitle(choice == .pocket ? "添加支付宝小荷包" : "新增账户")
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let initial = initialText.isEmpty ? 0.0 : openingBalance(initialText) else {
                            viewModel.problem = "期初余额最多保留两位小数"
                            return
                        }
                        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
                        if choice == .pocket, (viewModel.accountSummaries + viewModel.archivedAccounts).contains(where:{
                            $0.account.scope == scope && $0.account.name == title
                        }) {
                            viewModel.problem = "此账本已有同名账户，请检查已归档账户或更换名称。"
                            return
                        }
                        guard let id = viewModel.addAccount(
                            name: title,
                            scope: scope,
                            type: choice.storedType(scope),
                            initialYuan: initial,
                            keywordsCSV: choice == .pocket ? Account.pocketKeyword : keywordsText
                        ) else { return }
                        WalletColor.save(tint,for:id)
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
    @State private var personal = false
    private var local: Bool { viewModel.scope == .personal || (viewModel.scope == .all && personal) }

    var body: some View {
        NavigationStack {
            Form {
                if viewModel.scope == .all {
                    Picker("账本",selection:$personal) { Text("家庭").tag(false); Text("我的").tag(true) }.pickerStyle(.segmented)
                }
                TextField("目标名称", text: $name)
                TextField("目标金额（元）", text: $targetText)
                    .keyboardType(.decimalPad)
                TextField("当前已存（元）", text: $initialText)
                    .keyboardType(.decimalPad)
                TextField("预期达成时间（可选，如：2026年底）", text: $deadlineText)
            }
            .navigationTitle(local ? "新建个人存钱目标" : "新建家庭存钱目标")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        guard let target = openingBalance(targetText), target > 0,
                              let initial = initialText.isEmpty ? 0.0 : openingBalance(initialText),
                              initial >= 0 else {
                            viewModel.problem = "请输入正数目标和非负的已存金额，最多两位小数"
                            return
                        }
                        viewModel.addSavingsGoal(
                            name: name,
                            targetYuan: target,
                            initialYuan: initial,
                            deadlineText: deadlineText, personal: local
                        )
                        guard viewModel.problem == nil else { return }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || targetText.isEmpty)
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
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var name = ""
    @State private var scope: AccountScope = .private
    @State private var choice: AccountChoice = .standard(.debit)
    @State private var initialText = ""
    @State private var keywordsText = ""
    @State private var confirmDelete = false
    @State private var tint = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("账户名称", text: $name)
                    Picker("可见范围", selection: $scope) {
                        Text("仅自己可见（私密）").tag(AccountScope.private)
                        Text("双方共享（家庭同步）").tag(AccountScope.shared)
                    }
                    AccountChoicePicker(choice:$choice,name:$name,keywords:$keywordsText)
                    if hidden {
                        LabeledContent("期初余额", value: "¥****")
                    } else {
                        TextField("期初余额（元）", text: $initialText).keyboardType(.decimalPad)
                    }
                    if choice == .pocket {
                        LabeledContent("支付方式",value:Account.pocketName)
                    } else {
                        TextField("自动识别关键词（如 4 位尾号）", text: $keywordsText)
                    }
                }
                WalletColorPicker(selection:$tint)

                Section {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("删除账户")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .confirmationDialog(account.deletePrompt, isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除账户", role: .destructive) {
                    if viewModel.deleteAccount(account) {
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .ledgerAlert(viewModel)
            .navigationTitle("编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let initial = hidden ? Double(account.initialBalanceCents) / 100 : openingBalance(initialText) else {
                            viewModel.problem = "请填写有效的期初余额，最多两位小数"
                            return
                        }
                        let sameType = choice == (account.isAlipayPocket ? .pocket : .standard(account.type))
                        if name == account.name && scope == account.scope && sameType &&
                            initial == Double(account.initialBalanceCents) / 100.0 &&
                            (account.isAlipayPocket || keywordsText == account.matchKeywords.joined(separator:",")) {
                            WalletColor.save(tint,for:account.id)
                            dismiss()
                            return
                        }
                        if viewModel.updateAccount(
                            account,
                            name: name,
                            scope: scope,
                            type: choice.storedType(scope),
                            initialYuan: initial,
                            keywordsCSV: choice == .pocket && !account.isAlipayPocket ? Account.pocketKeyword : keywordsText
                        ) {
                            WalletColor.save(tint,for:account.id)
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = account.name
                tint = WalletColor.preference(account.id)
                scope = account.scope
                choice = account.isAlipayPocket ? .pocket : .standard(account.type)
                initialText = String(format: "%.2f", Double(account.initialBalanceCents) / 100.0)
                var keywords = account.matchKeywords
                // A legacy pocket may be identified by its name alone. Keep it identifiable after a rename.
                if account.isAlipayPocket && !keywords.contains(where:{ $0.contains(Account.pocketKeyword) }) {
                    keywords.insert(Account.pocketKeyword,at:0)
                }
                keywordsText = keywords.joined(separator: ",")
            }
        }
    }
}
