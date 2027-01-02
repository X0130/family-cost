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
    @AppStorage("wallet.layout.compact") private var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    let active: Bool
    @Environment(\.scenePhase) private var phase
    @Namespace private var cards
    @AppStorage("wallet.layout.stacked") private var stacked = true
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
    private func netAssets(_ scope:ViewScope) -> LedgerNetAssets {
        LedgerNetAssets(scope:scope,accounts:viewModel.accountSummaries,privateData:data,
                        goals:viewModel.savingsGoals,book:quotes.book)
    }
    @State private var showingAccount: Account?
    @State private var showAddGoal = false
    @State private var addingPlan:PlanPreset?
    @State private var pocketReview = false
    @State private var contributingGoal: SavingsGoal?
    @State private var settingGoal: SavingsGoal?
    @State private var wide = false
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var accountHeader: some View {
        let columns = wide && dynamicType <= .xLarge
        let layout = columns ? AnyLayout(HStackLayout(spacing:22)) : AnyLayout(VStackLayout(alignment:.leading,spacing:10))
        return layout {
            HStack(alignment:.top) {
                BalanceSummary(totals:netAssets(viewModel.scope),hidden:hideAmounts)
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
                    accountHeader.listRowBackground(LedgerPalette.panel)
                    if !quotes.feedback.isEmpty { Text(quotes.feedback).font(.caption).foregroundStyle(.secondary) }
                }
                if viewModel.scope == .all && viewModel.sharedAccounts.isEmpty && viewModel.privateAccounts.isEmpty {
                    Section { addAccountButton(shared:true) }
                } else {
                    if family && (!personal || !viewModel.sharedAccounts.isEmpty) {
                        accountSection(shared:true,summaries:viewModel.sharedAccounts)
                    }
                    if personal && (!family || !viewModel.privateAccounts.isEmpty) {
                        accountSection(shared:false,summaries:viewModel.privateAccounts)
                    }
                }
                Section {
                    NavigationLink { MonthlyPlans() } label: {
                        LabeledContent {
                            PlanPreview().font(.subheadline)
                        } label: {
                            Label("定期计划", systemImage: "calendar.badge.clock")
                        }
                    }
                }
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

                if !goals.isEmpty {
                    let shared = goals.contains { !$0.isLocalGoal && $0.followsNetAssets } ? netAssets(.family) : nil
                    let local = goals.contains { $0.isLocalGoal && $0.followsNetAssets } ? netAssets(.personal) : nil
                    Section(goalHeading) {
                        ForEach(goals) { goal in
                            savingsRow(goal,assets:goal.isLocalGoal ? local : shared)
                                .contextMenu {
                                    Button(role:.destructive) {
                                        viewModel.deleteSavingsGoal(goal)
                                    } label: { Label("删除目标",systemImage:"trash") }
                                }
                        }
                    }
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
                        Button { newAccount = .blank } label: { Label("账户（银行卡、小荷包等）",systemImage:"creditcard") }
                        if viewModel.scope != .personal {
                            Button { pocketReview = true } label: { Label("小荷包智能对账",systemImage:"checklist") }
                        }
                        Button { addInvestment = true } label: { Label("理财持仓",systemImage:"chart.line.uptrend.xyaxis") }
                        Menu {
                            ForEach(PlanPreset.allCases) { preset in
                                Button { addingPlan = preset } label: { Label(preset.rawValue,systemImage:preset.symbol) }
                            }
                        } label: { Label("定期计划",systemImage:"calendar.badge.plus") }
                        Button { showAddGoal = true } label: { Label("存钱目标",systemImage:"target") }
                    } label: {
                        HStack(spacing:4) {
                            Image(systemName:"plus").font(.subheadline.weight(.medium))
                            if !dynamicType.isAccessibilitySize { Text("新建").font(.subheadline.weight(.medium)) }
                        }.foregroundStyle(.primary)
                    }
                        .tint(.primary).accessibilityLabel("新建账户、持仓、计划或目标")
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
            .sheet(isPresented:$pocketReview) { PocketReview() }
            .sheet(item:$addingPlan) { preset in AddRecurringSheet(scope:viewModel.scope,preset:preset) }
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
                AddSavingsGoalSheet(quotes:quotes)
                    .presentationDetents([.medium,.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item:$settingGoal) { goal in
                GoalAmountSettings(goal:goal,quotes:quotes)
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

    private func savingsRow(_ goal:SavingsGoal,assets:LedgerNetAssets?) -> some View {
        let progress = goal.progress(netAssets:assets?.net ?? 0)
        let saved = Text("已存 " + MoneyFormat.display(progress.saved,hidden:hideAmounts)).fontWeight(.medium)
        let target = Text("目标 " + MoneyFormat.display(goal.targetCents,hidden:hideAmounts)).foregroundStyle(.secondary)
        return VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                VStack(alignment:.leading,spacing:3) {
                    Text(goal.name).font(.body.weight(.semibold))
                    let owner = viewModel.scope == .all ? (goal.isLocalGoal ? "我的" : "家庭") : ""
                    let source = goal.followsNetAssets ? (goal.isLocalGoal ? "跟随个人净资产" : "跟随家庭净资产") : owner
                    let deadline = goal.deadlineText.isEmpty ? "" : "计划 " + goal.deadlineText
                    if !source.isEmpty || !deadline.isEmpty {
                        Text([source,deadline].filter { !$0.isEmpty }.joined(separator:" · "))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength:0)
                if !goal.followsNetAssets {
                    Button { contributingGoal = goal } label: {
                        Text("存一笔").font(.subheadline.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.borderless).accessibilityLabel("存入" + goal.name)
                }
                Button { settingGoal = goal } label: {
                    Image(systemName:"gearshape").foregroundStyle(.secondary)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(goal.name + "，已存设置")
            }
            ViewThatFits(in:.horizontal) {
                HStack { saved; Spacer(); target }
                VStack(alignment:.leading,spacing:4) { saved; target }
            }.font(.subheadline.monospacedDigit())
            if !hideAmounts {
                ProgressView(value:progress.fraction).accessibilityLabel("存钱进度")
                    .animation(reduced ? nil : .snappy,value:progress.fraction)
                HStack {
                    if progress.remaining > 0 {
                        Text("还差 " + MoneyFormat.yuan(fromCents:progress.remaining))
                        Spacer()
                        Text("\(Int(progress.fraction * 100))%")
                    } else {
                        Label("目标达成",systemImage:"checkmark").foregroundStyle(.tint)
                    }
                }.font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            if goal.followsNetAssets {
                if !hideAmounts && assets?.incomplete == true {
                    Text("部分持仓暂未计入").font(.footnote).foregroundStyle(.secondary)
                }
            } else if !goal.isLocalGoal {
                DepositShares(goal:goal,hidden:hideAmounts)
            }
        }
        .padding(.vertical,5)
        .sensoryFeedback(.success,trigger:progress.fraction >= 1) { _,value in value }
        .animation(reduced ? nil : .snappy,value:progress.fraction >= 1)
    }

    private func addAccountButton(shared: Bool) -> some View {
        Button { newAccount = shared ? .blank : .personal } label: {
            Label("添加账户",systemImage:"plus.circle").foregroundStyle(.primary)
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func accountSection(shared:Bool,summaries:[AccountBalanceSummary]) -> some View {
        let title = shared ? (viewModel.scope == .all ? "家庭共享账户" : "共享账户") : "个人账户"
        let canFold = stacked && !compact && summaries.count > 1
        let folded = canFold && !expanded.contains(title)
        return Section {
            if summaries.isEmpty {
                addAccountButton(shared:shared)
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
                .listRowBackground(compact || folded ? LedgerPalette.panel : Color.clear)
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
            HStack {
            if canFold {
                Button { setExpanded(folded,title:title) } label: {
                    HStack {
                        Text(title).font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName:folded ? "chevron.down" : "chevron.up").font(.footnote.weight(.semibold))
                    }.foregroundStyle(Color(uiColor:.secondaryLabel)).frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityLabel((folded ? "展开" : "收起") + title)
                .simultaneousGesture(DragGesture(minimumDistance:18).onEnded { gesture in
                    let d = gesture.translation
                    if abs(d.height) > abs(d.width), abs(d.height) > 28 { setExpanded(d.height < 0,title:title) }
                })
            } else { Text(title) }
                Spacer(minLength:0)
                Menu {
                    Picker("账户显示方式", selection: Binding(get: { compact ? 2 : (stacked ? 1 : 0) }, set: { choice in
                        expanded.removeAll()
                        compact = choice == 2
                        stacked = choice == 1
                    })) {
                        Text("卡片").tag(0)
                        Text("堆叠").tag(1)
                        Text("列表").tag(2)
                    }
                } label: {
                    Image(systemName:"rectangle.3.group").frame(width:44,height:44)
                }.accessibilityLabel("账户显示方式").tint(.secondary)
            }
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
        let warm = account.isAlipayPocket || account.type == .credit
        Image(systemName:account.walletSymbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(custom == nil ? (warm ? LedgerPalette.apricot : LedgerPalette.pine) : Color.white)
            .frame(width:size,height:size)
            .background(custom ?? (warm ? LedgerPalette.peach : LedgerPalette.sage),in:Circle())
            .accessibilityHidden(true)
    }
}

private struct AccountBalanceInk: ViewModifier {
    @AppStorage("fc_color_amounts") private var colorAmounts = true
    let balance: Int
    let hidden: Bool
    func body(content:Content) -> some View {
        let tone:Color = balance == 0 ? .secondary : balance < 0 ? LedgerPalette.outflow : LedgerPalette.pine
        content.foregroundStyle(hidden || !colorAmounts ? Color.primary : tone)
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
                .modifier(AccountBalanceInk(balance:summary.currentBalanceCents,hidden:hidden))
                .contentTransition(.numericText())
        }
        .padding(.horizontal,16).padding(.vertical,13)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background {
            let edge = UnevenRoundedRectangle(topLeadingRadius:16,topTrailingRadius:16)
            edge.fill(LedgerPalette.panel)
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
                    .modifier(AccountBalanceInk(balance:summary.currentBalanceCents,hidden:hideAmounts))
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
                    .modifier(AccountBalanceInk(balance:summary.currentBalanceCents,hidden:hideAmounts))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(16)
            .background(LedgerPalette.panel,in:RoundedRectangle(cornerRadius:18,style:.continuous))
        }
    }
}

private struct AccountDetails: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    let accountID: String
    @State private var transactions: [TransactionRecord] = []
    private enum HistoryState: Equatable { case loading, loaded, failed }
    @State private var historyState = HistoryState.loading
    @State private var pocketReview = false
    @State private var retry = 0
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

    private func overview(_ summary: AccountBalanceSummary) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                WalletMark(account:summary.account).id(tintRevision)
                Text(summary.account.name).font(.body.weight(.medium))
                Spacer()
                if summary.account.typeLabel != summary.account.name {
                    Text(summary.account.typeLabel).font(.footnote).foregroundStyle(.secondary)
                }
            }
            PeekMoney(cents:summary.currentBalanceCents,hidden:hidden)
                .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.5)
            if historyState == .loaded && !transactions.isEmpty {
                let month = transactions.filter { Calendar.current.isDate($0.occurredDate, equalTo: Date(), toGranularity: .month) }
                let amounts = month.map(delta)
                let incoming = amounts.filter { $0 > 0 }.reduce(0, +)
                let outgoing = -amounts.filter { $0 < 0 }.reduce(0, +)
                Divider()
                Group {
                    LabeledContent("本月流入",value:MoneyFormat.display(incoming,hidden:hidden))
                    LabeledContent("本月流出",value:MoneyFormat.display(outgoing,hidden:hidden))
                }.font(.subheadline.monospacedDigit())
            }
        }.padding(.vertical,6)
    }

    @ViewBuilder private var history: some View {
        switch historyState {
        case .loading:
            ProgressView("正在读取流水").frame(maxWidth:.infinity).padding(.vertical,8)
        case .failed:
            LabeledContent("流水读取失败") {
                Button("重试") { retry += 1 }.buttonStyle(.borderless)
            }
        case .loaded:
            if transactions.isEmpty {
                Text("暂无流水").foregroundStyle(.secondary)
            } else {
                let calendar = Calendar.current
                let groups = Dictionary(grouping:transactions) { calendar.startOfDay(for:$0.occurredDate) }
                ForEach(groups.keys.sorted(by: >),id:\.self) { date in
                    Section {
                        ForEach(groups[date] ?? []) { tx in
                            Button { detail = tx } label: {
                                VStack(alignment:.leading,spacing:2) {
                                    TransactionRow(tx:tx)
                                    if tx.type == .transfer {
                                        Text(tx.targetAccountId == accountID ? "转入" : "转出")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .billSwipeActions(tx,editing:$editingBill,model:model)
                        }
                    } header: { Text(date.formatted(date:.abbreviated,time:.omitted)) }
                }
            }
        }
    }

    var body: some View {
        List {
            if let summary {
                Section {
                    overview(summary)
                    if summary.account.isAlipayPocket && summary.account.scope == .shared {
                        Button { pocketReview = true } label: { Label("小荷包智能对账",systemImage:"checklist") }
                    }
                }
                if !hidden && historyState == .loaded && !transactions.isEmpty {
                    Section("近六个月余额") {
                        MonthlyChart(values: balances(summary.currentBalanceCents), selection: $selection)
                    }
                }
                DisclosureGroup("账户管理") {
                    if !hidden {
                        NavigationLink("校准余额") { CalibrateBalance(summary: summary) }
                    }
                    if summary.account.type == .credit {
                        NavigationLink("账单日与还款提醒") { CardDates(account: summary.account) }
                    }
                    Button("归档账户") { archive = true }
                }
                history
            } else {
                Text("此账户已不在当前账本中").foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(14)
        .contentMargins(.top,8,for:.scrollContent)
        .confirmationDialog("仅在本机隐藏账户，停止自动匹配并移出资产总计。保留历史流水。", isPresented: $archive, titleVisibility: .visible) {
            Button("归档") {
                WalletPrefs.setArchived(true, id: accountID)
                model.reload()
                dismiss()
            }
        }
        .modifier(LedgerWidth())
        .sheet(isPresented:$pocketReview) { PocketReview(accountID:accountID) }
        .navigationTitle("账户详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("编辑") { edit = true }.disabled(summary == nil) }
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
        .task(id:[model.dataRevision,retry]) {
            if transactions.isEmpty || historyState == .failed { historyState = .loading }
            do {
                let id = accountID
                let ledger = model.scope
                let rows = try await Task.detached(priority: .userInitiated) {
                    try DatabaseManager.shared.fetchTransactions(scope: ledger, accountID: id)
                }.value
                guard !Task.isCancelled else { return }
                transactions = rows
                historyState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                historyState = .failed
                model.problem = error.localizedDescription
            }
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

struct AddAccountSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var scope: AccountScope = .shared
    @State private var choice: AccountChoice
    private let presetPocket: Bool
    init(scope:AccountScope,pocket:Bool) {
        presetPocket = pocket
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
                Section {
                    WalletField(title:"账户名称",text:$name,prompt:"必填",numeric:false)
                    if presetPocket { LabeledContent("账本",value:"家庭") }
                    else if viewModel.scope == .all {
                        Picker("可见范围", selection: $scope) {
                            Text("家庭共享").tag(AccountScope.shared)
                            Text("仅自己可见").tag(AccountScope.private)
                        }
                    } else { LabeledContent("账本",value:viewModel.scope.rawValue) }
                    if !presetPocket { AccountChoicePicker(choice:$choice,name:$name,keywords:$keywordsText) }
                    WalletField(title:"期初余额（元）",text:$initialText)
                }
                AccountMatching(choice:choice,keywords:$keywordsText)
                WalletColorPicker(selection:$tint)
            }
            .navigationTitle("新建账户")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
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

private struct AccountMatching: View {
    let choice: AccountChoice
    @Binding var keywords: String
    var body: some View {
        Section {
            if choice == .pocket {
                Text("家庭小荷包可用截图或 CSV 对账。期初余额不含准备补录的交易。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                DisclosureGroup("自动匹配") {
                    WalletField(title:"识别关键词",text:$keywords,prompt:"选填",numeric:false)
                    Text("可填卡号后四位，多个关键词用逗号分隔。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct GoalAmountSection: View {
    @EnvironmentObject private var model:AppViewModel
    @ObservedObject var quotes:WalletQuotes
    @AppStorage("fc15_holdings") private var data = Data()
    @AppStorage("fc_hide_amounts") private var hidden = false
    let personal:Bool
    let manual:Int?
    @Binding var linked:Bool
    var goalName:String? = nil

    var body:some View {
        let assets = LedgerNetAssets(scope:personal ? .personal : .family,accounts:model.accountSummaries,
                                    privateData:data,goals:model.savingsGoals,book:quotes.book)
        Section {
            Toggle(personal ? "跟随个人净资产" : "跟随家庭净资产",isOn:$linked)
            if linked {
                LabeledContent("已存",value:MoneyFormat.display(assets.net,hidden:hidden)).monospacedDigit()
                if let manual, manual > 0 {
                    LabeledContent("关闭后恢复",value:MoneyFormat.display(manual,hidden:hidden))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            } else if let manual {
                LabeledContent("已存",value:MoneyFormat.display(manual,hidden:hidden)).monospacedDigit()
            }
        } header: {
            if let goalName {
                Text(goalName).textCase(nil).font(.headline).foregroundStyle(.primary)
                    .fixedSize(horizontal:false,vertical:true)
            }
        } footer: {
            VStack(alignment:.leading,spacing:4) {
                Text(linked ? "已存金额随净资产增减，关闭后恢复手动存款。" : "开启后，已存金额将随账户余额、负债和理财市值一起变化。")
                if !personal { Text("此设置与家人共享。") }
                if linked && !hidden && assets.incomplete { Text("部分持仓暂未计入净资产。") }
            }
        }
    }
}

private struct GoalAmountSettings: View {
    @EnvironmentObject private var viewModel:AppViewModel
    @Environment(\.dismiss) private var dismiss
    let goal:SavingsGoal
    let quotes:WalletQuotes
    @State private var linked:Bool

    init(goal:SavingsGoal,quotes:WalletQuotes) {
        self.goal = goal
        self.quotes = quotes
        _linked = State(initialValue:goal.followsNetAssets)
    }

    var body:some View {
        NavigationStack {
            Form {
                GoalAmountSection(quotes:quotes,personal:goal.isLocalGoal,manual:goal.currentCents,
                                  linked:$linked,goalName:goal.name)
            }
            .navigationTitle("已存设置")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        viewModel.setGoalTracking(goal,enabled:linked)
                        if viewModel.problem == nil { dismiss() }
                    }.disabled(linked == goal.followsNetAssets)
                }
            }
        }
    }
}

private struct AddSavingsGoalSheet: View {
    let quotes:WalletQuotes
    @State private var linked = false
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var targetText = ""
    @State private var initialText = "0"
    @State private var deadlineText = ""
    @State private var personal = false
    private var manualCents:Int? {
        initialText.isEmpty ? 0 : MoneyFormat.parse(initialText.replacingOccurrences(of:",",with:"."))
    }
    private var local: Bool { viewModel.scope == .personal || (viewModel.scope == .all && personal) }

    var body: some View {
        NavigationStack {
            Form {
                if viewModel.scope == .all {
                    Picker("账本",selection:$personal) { Text("家庭").tag(false); Text("我的").tag(true) }.pickerStyle(.segmented)
                }
                WalletField(title:"目标名称",text:$name,prompt:"必填",numeric:false)
                WalletField(title:"目标金额（元）",text:$targetText)
                if !linked { WalletField(title:"已存金额（元）",text:$initialText) }
                WalletField(title:"计划完成时间",text:$deadlineText,prompt:"选填",numeric:false)
                GoalAmountSection(quotes:quotes,personal:local,manual:linked ? manualCents : nil,linked:$linked)
                    .disabled(!linked && manualCents == nil)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(viewModel.scope == .all ? "新建存钱目标" : local ? "新建个人存钱目标" : "新建家庭存钱目标")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        guard let target = MoneyFormat.parse(targetText.replacingOccurrences(of:",",with:".")), target > 0,
                              let initial = manualCents else {
                            viewModel.problem = "请输入正数目标和非负的已存金额，最多两位小数"
                            return
                        }
                        viewModel.addSavingsGoal(
                            name: name,
                            targetCents: target,
                            initialCents: initial,
                            deadlineText: deadlineText, personal: local, followsNetAssets: linked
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
                Section(goal.name) {
                    WalletField(title:"存入金额（元）",text:$amountText)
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
                    WalletField(title:"账户名称",text:$name,prompt:"必填",numeric:false)
                    Picker("可见范围", selection: $scope) {
                        Text("仅自己可见").tag(AccountScope.private)
                        Text("家庭共享").tag(AccountScope.shared)
                    }
                    AccountChoicePicker(choice:$choice,name:$name,keywords:$keywordsText)
                    if hidden {
                        LabeledContent("期初余额", value: "¥****")
                    } else {
                        WalletField(title:"期初余额（元）",text:$initialText)
                    }
                }
                AccountMatching(choice:choice,keywords:$keywordsText)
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
            .scrollDismissesKeyboard(.interactively)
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

private struct PlanPreview:View {
    @EnvironmentObject private var model:AppViewModel
    @AppStorage("fc15_mask_names") private var mask = false
    @State private var now = Date()
    @State private var states:[String:PlanPaymentState] = [:]
    @State private var failed = false

    private var summary:String {
        let plans = model.visiblePlans
        guard !plans.isEmpty else { return "转账、车贷、房租" }
        guard !failed else { return "点开重新加载" }
        let due = plans.filter { $0.due(in:now) != nil }
        guard !due.isEmpty else { return "本月暂无安排" }
        guard due.allSatisfy({ states[$0.id] != nil }) else { return "查看安排" }
        let pending = due.filter { states[$0.id]?.booked != true && states[$0.id] != .removed }
        let repair = pending.filter { item in
            if item.isTransfer { return model.planPair(item) == nil }
            return item.automaticFrom != nil && !item.paymentAccountID.isEmpty &&
                !model.planAccounts(personal:item.personal).contains { $0.id == item.paymentAccountID && item.accepts($0) }
        }
        if !repair.isEmpty { return "\(repair.count) 笔需重选账户" }
        let review = pending.filter { item in
            states[item.id] != .pending ||
            model.deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(now)) == true ||
            (item.due(in:now) ?? now) < Calendar.current.startOfDay(for:now)
        }
        if !review.isEmpty { return "\(review.count) 笔待核对" }
        guard let next = pending.min(by:{ ($0.due(in:now) ?? now) < ($1.due(in:now) ?? now) }),
              let day = next.due(in:now) else {
            return due.contains { states[$0.id] == .removed } ? "本月已处理" : "本月已全部入账"
        }
        let date = Calendar.current.isDateInToday(day) ? "今天" : "\(Calendar.current.component(.day,from:day)) 日"
        return date + " · " + (mask ? "待入账" : next.name)
    }

    var body:some View {
        Text(summary).lineLimit(2).multilineTextAlignment(.trailing)
            .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in now = Date() }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in now = Date() }
            .task(id:"\(now)-\(model.dataRevision)-\(model.scope.rawValue)") {
                let plans = model.visiblePlans, month = now
                do {
                    let result = try await Task.detached(priority:.utility) {
                        try DatabaseManager.shared.paymentStates(plans,in:month)
                    }.value
                    guard !Task.isCancelled else { return }
                    states = result
                    failed = false
                } catch { if !Task.isCancelled { failed = true } }
            }
    }
}
