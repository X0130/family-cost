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
    @Environment(\.dynamicTypeSize) private var textSize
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
    @AppStorage("fc15_localOnly") private var localOnly = false
    @State private var showPocket = false
    @State private var pocketCount = 0

    private func refreshPocketCount() {
        pocketCount = (try? DatabaseManager.shared.pendingPocketCount()) ?? 0
    }

    private var pocketEntry:some View {
        Button { showPocket = true } label: {
            HStack(spacing:10) {
                Label(pocketCount > 0 ? "小荷包通知待核对" : "小荷包智能对账",systemImage:"tray")
                    .foregroundStyle(.primary)
                Spacer(minLength:4)
                if pocketCount > 0 {
                    Text("\(pocketCount) 笔").fontWeight(.semibold).foregroundStyle(LedgerPalette.pine)
                }
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight:36).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var operation: BatchChange?
    @State private var pendingCategory: String?
    @State private var bulkCategory = false
    @State private var pendingBatch: [TransactionRecord] = []
    @State private var copying: TransactionRecord?
    @AppStorage("fc18_show_budget") private var showBudget = true
    @AppStorage("fc18_show_pins") private var showPins = true
    @AppStorage("fc18_show_change") private var showChange = false
    @AppStorage("fc_layout_v13") private var layout = HomeLayout.standard
    @AppStorage("fc_favorites_v13") private var pins = ""
    @AppStorage("fc_personal_limit") private var personalLimit = 0
    @State private var chosen: Date?
    @State private var refund: TransactionRecord?
    @State private var previousNet: Int?
    @Environment(\.ledgerAccent) private var accent
    @AppStorage("fc15_mask_names") private var hideNames = false
    @State private var collapsed = false
    @State private var dayDetail: Date?
    private var pinnedTotal: String {
        let rows = results
        let income = rows.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
        let cost = rows.reduce(0) { $0 + $1.netCost }
        return "收 " + money(income) + "  支 " + money(cost)
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filtering: Bool {
        chosen != nil || !filterCategoryId.isEmpty || !filterMemberName.isEmpty || !searchText.isEmpty || range != .month
    }

    private var source: [TransactionRecord] {
        if range == .month { return viewModel.transactions }
        return loadedHistoryKey == historyKey ? history : []
    }

    private var results: [TransactionRecord] {
        guard let chosen else { return matching }
        return matching.filter { Calendar.current.isDate($0.occurredDate, inSameDayAs: chosen) }
    }

    private var matching: [TransactionRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.filter { tx in
            if !filterCategoryId.isEmpty && tx.categoryId != filterCategoryId && BillCategory.find(tx.categoryId).groupID != filterCategoryId { return false }
            if !filterMemberName.isEmpty && tx.paidByName != filterMemberName { return false }
            if query.isEmpty { return true }
            return [tx.merchant, tx.note, tx.eventTag, tx.paymentLabel, BillCategory.find(tx.categoryId).name]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ledger
                    .navigationDestination(item:$dayDetail) { date in
                        BillList(title:date.formatted(.dateTime.month().day()),records:results.filter {
                            Calendar.current.isDate($0.occurredDate,inSameDayAs:date)
                        })
                    }
            }
            .background(LedgerPalette.paper)
            .navigationTitle("账单")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement:.navigationBarDrawer(displayMode:.automatic), prompt: "搜索商户、备注或标签")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selecting { Button("取消") { stopSelection() } }
                    else { HomeScopeMenu() }
                }
                ToolbarItem(placement: .principal) {
                    if selecting { Text("已选 \(selected.count) 笔").font(.headline) }
                    else if collapsed {
                        Button { withAnimation { collapsed = false } } label: {
                            VStack(spacing: 0) {
                                Text(range == .month ? viewModel.selectedMonthTitle : range.rawValue).font(.caption)
                                Text(pinnedTotal).font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.62)
                            }
                        }.accessibilityHint("显示月份选择")
                    } else if range == .month { LedgerMonthPicker(compact: true, chosen:$chosen) }
                    else { Button(range.rawValue) { range = .month } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if selecting {
                        Button(selected.count == results.count ? "全不选" : "全选") {
                            selected = selected.count == results.count ? [] : Set(results.map(\.id))
                        }
                    } else { ProfileButton() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting { selectionTools }
            }
            .sheet(isPresented: $bulkCategory, onDismiss: {
                if let id = pendingCategory {
                    pendingCategory = nil
                    operation = .category(id)
                }
            }) {
                CategoryPicker(kind: picked.first?.type ?? .expense) { id in
                    pendingBatch = picked
                    pendingCategory = id
                }
            }
            .sheet(item: $copying) { tx in
                QuickAddTransactionSheet(initialScope: tx.isFamilyBill ? .family : .personal, template: tx, onSaved: {})
            }
            .confirmationDialog(batchTitle, isPresented: Binding(get: { operation != nil }, set: { if !$0 { operation = nil } }),
                                titleVisibility: .visible, presenting: operation) { change in
                if case .delete = change {
                    Button("删除所选账单", role: .destructive) { apply(change) }
                } else { Button("确认修改") { apply(change) } }
            }
            .onChange(of: results.map(\.id)) { _, ids in
                if selecting { selected.formIntersection(ids) }
            }
            .ledgerMoveDialog($moveCandidate)
            .sheet(item: $detail) { BillPager($0,in:results) }
            .sheet(item: $editing) { EditTransactionSheet(tx: $0) }
            .sheet(isPresented:$showPocket,onDismiss:refreshPocketCount) { PocketReview() }
            .sheet(isPresented: $showPendingReview) {
                PendingReviewSheet()
                    .presentationDetents([.medium, .large])
            }
            .sensoryFeedback(.selection, trigger: viewModel.scope)
            .sensoryFeedback(.selection, trigger: viewModel.selectedMonth)
            .onChange(of: viewModel.selectedMonth) { chosen = nil }
            .onChange(of:viewModel.jumpToBill,initial:true) {
                guard let id = viewModel.jumpToBill else { return }
                clearFilters()
                chosen = nil
                stopSelection()
                detail = viewModel.transactions.first { $0.id == id }
                viewModel.jumpToBill = nil
            }
            .onChange(of: range) { chosen = nil }
            .sheet(item:$refund) { original in
                QuickAddTransactionSheet(initialScope:original.isFamilyBill ? .family : .personal,template:original,linkingRefund:true,onSaved:{})
            }
            .task(id:"\(viewModel.dataRevision)-\(viewModel.scope.rawValue)") { await loadComparison() }
            .onChange(of: viewModel.scope) { clearFilters(); previousNet = nil; stopSelection() }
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
            Button { selecting = true } label: { Label("批量选择", systemImage: "checkmark.circle") }
                .disabled(results.isEmpty)
            Divider()
            Picker("时间", selection: $range) {
                ForEach(SearchRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("分类", selection: $filterCategoryId) {
                Text("全部分类").tag("")
                let used = Set(source.map(\.categoryId))
                ForEach(BillCategory.all.filter { used.contains($0.id) || $0.id == filterCategoryId || BillCategory.roots.contains($0) }) {
                    Label($0.name, systemImage: $0.symbol).tag($0.id)
                }
            }
            .pickerStyle(.menu)
            if viewModel.scope != .personal {
            Picker("付款人", selection: $filterMemberName) {
                Text("所有人").tag("")
                ForEach(Set(source.map(\.paidByName)).sorted(), id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            }
            if filtering { Button("清除筛选", action: clearFilters) }
        } label: {
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .foregroundStyle(filtering ? accent : Color.secondary)
                .frame(width:44,height:44).contentShape(Rectangle())
        }
        .accessibilityLabel("筛选与批量操作")
    }

    private var picked: [TransactionRecord] { results.filter { selected.contains($0.id) } }

    private var batchTitle: String {
        switch operation {
        case .delete: return "删除 \(picked.count) 笔账单？可在最近删除中恢复。"
        case .move(let ledger):
            return ledger == DatabaseManager.familyLedgerID
                ? "将 \(picked.count) 笔账单转到家庭？家人将看到商户、金额、备注和标签。"
                : "移至个人后，同步将从家人的账本移除这些账单。"
        case .category(let id): return "将 \(picked.count) 笔账单改为「\(BillCategory.find(id).name)」？"
        case nil: return ""
        }
    }

    private func stopSelection() { selected.removeAll(); selecting = false }
    private func requestBatch(_ change: BatchChange) {
        pendingBatch = picked
        operation = change
    }

    private func apply(_ change: BatchChange) {
        guard pendingBatch == picked else {
            viewModel.problem = "所选账单已发生变化，请重新核对"
            return
        }
        if viewModel.applyBatch(pendingBatch, change: change) { stopSelection() }
    }

    private var selectionTools: some View {
        HStack {
            Button("改分类") {
                let kinds = Set(picked.map { $0.type == .refund ? TransactionType.expense : $0.type })
                guard kinds.count == 1, !kinds.contains(.transfer), !picked.contains(where: { $0.refundOf != nil }) else {
                    viewModel.problem = "请只选同类型的收入或支出，关联退款跟随原消费"
                    return
                }
                bulkCategory = true
            }
            Spacer()
            Menu("移到账本") {
                Button("家庭") { requestBatch(.move(DatabaseManager.familyLedgerID)) }
                Button("个人") { requestBatch(.move(DatabaseManager.personalLedgerID)) }
            }
            Spacer()
            Button("删除", role: .destructive) { requestBatch(.delete) }
        }
        .disabled(selected.isEmpty)
        .padding().background(.regularMaterial)
    }

    private func clearFilters() {
        chosen = nil
        filterCategoryId = ""
        filterMemberName = ""
        searchText = ""
        range = .month
    }

    private var ledger: some View {
        let rows = results
        let days = Dictionary(grouping: rows) { Calendar.current.startOfDay(for: $0.occurredDate) }
        return List {
            ForEach(HomeLayout.sections(layout), id: \.self) { module in
                if module == "摘要" {
                    Section {
                        summary(rows)
                            .listRowBackground(LedgerPalette.summary)
                            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).maxY < 12 } action: { collapsed = $0 }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .simultaneousGesture(DragGesture(minimumDistance:30).onEnded { gesture in
                                let d = gesture.translation
                                if range == .month && abs(d.width) > 58 && abs(d.width) > abs(d.height)*2 {
                                    viewModel.shiftMonth(by:d.width < 0 ? 1 : -1)
                                }
                            })
                    }
                } else if module == "预算" && showBudget && !filtering && viewModel.scope != .all {
                    let limit = viewModel.scope == .personal ? personalLimit : viewModel.familyBudgetCents
                    if limit > 0 {
                        Section { BudgetMeter(limit:limit,spent:rows.reduce(0) { $0 + $1.netCost },month:viewModel.selectedMonth,hidden:hideAmounts) }
                    }
                } else if module == "常用" && showPins && !pins.isEmpty && !filtering && !selecting && !hideAmounts && !hideNames {
                    FavoritesBar { copying = $0 }
                }
            }

            if !filtering && !selecting && !localOnly && viewModel.scope != .personal &&
                (pocketCount > 0 || viewModel.sharedAccounts.contains(where:{ $0.account.isAlipayPocket })) {
                pocketEntry
            }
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
                    Text(filtering ? "换个关键词或扩大时间范围" : "轻点 ＋ 记账，长按说出账单")
                } actions: {
                    if filtering { Button("清除筛选", action: clearFilters) }
                }
                .listRowBackground(Color.clear)
            }

            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                let items = days[day] ?? []
                Section {
                    ForEach(items) { tx in
                        row(tx)
                            .listRowBackground(billBackground(tx))
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                } header: {
                    let net = items.reduce(0) { $0 + $1.netCost }
                    Button { dayDetail = day } label: {
                        HStack(spacing:6) {
                            Text(Calendar.current.isDateInToday(day) ? "今天" : Calendar.current.isDateInYesterday(day) ? "昨天" : day.formatted(.dateTime.month().day().weekday()))
                                .fontWeight(.medium).foregroundStyle(.primary)
                            Spacer(minLength:4)
                            HStack(spacing:4) {
                                Text(net == 0 ? "\(items.count) 笔" : "净支出 " + money(net)).monospacedDigit()
                                Image(systemName:"chevron.right").font(.caption2)
                            }.foregroundStyle(Color(uiColor:.secondaryLabel))
                        }.frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(selecting).accessibilityHint("查看当天明细").textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: rows.first?.id)
        .listSectionSpacing(12)
        .modifier(LedgerWidth())
        .contentMargins(.top, 8, for: .scrollContent)
        .refreshable { await viewModel.refreshFromCloud() }
        .onChange(of:viewModel.dataRevision,initial:true) { _,_ in refreshPocketCount() }
        .onReceive(NotificationCenter.default.publisher(for:.pocketInboxChanged)) { _ in refreshPocketCount() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in refreshPocketCount() }
    }

    private func billBackground(_ tx:TransactionRecord) -> some View {
        let highlighted = viewModel.entryNotice?.rows.contains { $0.id == tx.id } == true
        return LedgerPalette.panel
            .overlay(accent.opacity(highlighted ? 0.09 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:highlighted)
    }

    private func loadComparison() async {
        previousNet = nil
        let c = Calendar.current
        let month = viewModel.selectedMonth
        let scope = viewModel.scope
        guard let first = c.dateInterval(of:.month,for:month)?.start,
              let previous = c.date(byAdding:.month,value:-1,to:first) else { return }
        let cutoff = c.isDate(month,equalTo:Date(),toGranularity:.month) ? min(first,c.date(byAdding:.day,value:c.component(.day,from:Date()),to:previous) ?? first) : first
        do {
            let rows = try await Task.detached { try DatabaseManager.shared.fetchTransactions(scope:scope,interval:DateInterval(start:previous,end:cutoff)) }.value
            if !Task.isCancelled && !rows.isEmpty { previousNet = rows.reduce(0) { $0 + $1.netCost } }
        } catch { if !Task.isCancelled { viewModel.problem = error.localizedDescription } }
    }

    private func money(_ cents: Int) -> String {
        MoneyFormat.ledgerAmount(cents, hidden: hideAmounts)
    }

    private func netAmount(_ expense:Int) -> some View {
        let amount = PeekMoney(cents:expense,hidden:hideAmounts)
            .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit())
            .foregroundStyle(hideAmounts || expense == 0 ? Color.primary : expense > 0 ? LedgerPalette.outflow : LedgerPalette.pine)
            .lineLimit(1)
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : .snappy, value:expense)
        return ViewThatFits(in:.horizontal) {
            if !textSize.isAccessibilitySize && !filtering && !hideAmounts {
                HStack(spacing:10) {
                    amount.fixedSize()
                    Spacer(minLength:0)
                    LedgerHouse()
                }
            }
            amount.minimumScaleFactor(0.55)
        }
    }

    private func subtotal(_ label:String, _ value:Int, _ color:Color) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).foregroundStyle(LedgerPalette.quiet)
            Text(money(value)).font(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(hideAmounts || value == 0 ? Color.primary : color)
                .lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .accessibilityElement(children:.combine)
    }

    private func summary(_ rows: [TransactionRecord]) -> some View {
        let expense = rows.reduce(0) { $0 + $1.netCost }
        let income = rows.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
        return VStack(alignment: .leading, spacing: 6) {
            if filtering {
                HStack {
                    Text([chosen?.formatted(.dateTime.month().day()) ?? range.rawValue, BillCategory.all.first { $0.id == filterCategoryId }?.name ?? "",
                          filterMemberName].filter { !$0.isEmpty }.joined(separator: " · "))
                    Spacer()
                    Button("清除", action: clearFilters).buttonStyle(.borderless)
                }
                .font(.subheadline)
            }
            HStack(spacing: 0) {
                Text(filtering ? "\(rows.count) 笔 · 净支出" : "月净支出").font(.subheadline)
                Spacer()
                Button { hideAmounts.toggle() } label: {
                    Image(systemName: hideAmounts ? "eye.slash" : "eye").frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
                if !selecting { filters.buttonStyle(.plain) }
            }.foregroundStyle(.secondary)
            netAmount(expense)
            if showChange, !filtering, !hideAmounts, let previousNet {
                let difference = expense - previousNet
                Label("较上月同期" + (difference > 0 ? "多 " : difference < 0 ? "少 " : "") + (difference == 0 ? "持平" : money(abs(difference))),
                      systemImage:difference == 0 ? "minus" : difference > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.caption.weight(.medium)).foregroundStyle(difference > 0 ? Color.orange : Color.secondary)
            }
            Divider().padding(.vertical,4)
            let compactTotals = textSize.isAccessibilitySize || (!hideAmounts && max(money(income).count,money(income-expense).count) > 13)
            let totals = compactTotals ? AnyLayout(VStackLayout(alignment:.leading,spacing:9)) : AnyLayout(HStackLayout(spacing:12))
            totals {
                subtotal("收入",income,LedgerPalette.pine)
                subtotal("结余",income-expense,income < expense ? LedgerPalette.outflow : LedgerPalette.balance)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private func row(_ tx: TransactionRecord) -> some View {
        if selecting {
            Button {
                if !selected.insert(tx.id).inserted { selected.remove(tx.id) }
            } label: {
                HStack {
                    Image(systemName: selected.contains(tx.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
                    TransactionRow(tx: tx)
                }
            }.buttonStyle(.plain).accessibilityAddTraits(selected.contains(tx.id) ? .isSelected : [])
        } else { normalRow(tx) }
    }

    private func normalRow(_ tx: TransactionRecord) -> some View {
        Button { detail = tx } label: { TransactionRow(tx: tx) }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading, allowsFullSwipe: false) { moveButton(tx) }
            .billSwipeActions(tx, editing: $editing, model: viewModel)
            .contextMenu {
                if tx.type == .expense || tx.type == .income {
                    let list = pins.components(separatedBy: ",").filter { !$0.isEmpty }
                    let pinned = list.contains(tx.id)
                    Button {
                        pins = pinned ? list.filter { $0 != tx.id }.joined(separator: ",") : ([tx.id] + list).prefix(12).joined(separator: ",")
                    } label: { Label(pinned ? "取消常用" : "设为常用", systemImage: pinned ? "pin.slash" : "pin") }
                }
                if tx.type == .expense {
                    Button { refund = tx } label: { Label("关联退款",systemImage:"arrow.uturn.backward") }
                }
                Button { copying = tx } label: { Label("复制记账", systemImage: "plus.square.on.square") }
                Button { selecting = true; selected = [tx.id] } label: { Label("多选", systemImage: "checkmark.circle") }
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
        .tint(.gray)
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
        case .expense: return "−" + MoneyFormat.ledgerAmount(amountCents)
        case .transfer: return "⇄ " + MoneyFormat.ledgerAmount(amountCents)
        case .income, .refund: return "+" + MoneyFormat.ledgerAmount(amountCents)
        }
    }
}

extension BillCategory {
    var tint: Color {
        let shade = UserDefaults.standard.integer(forKey:"fc15_color_" + id)
        if (1...CategoryPrefs.colors.count).contains(shade) { return CategoryPrefs.colors[shade-1] }
        switch groupID {
        case "dining": return .orange
        case "groceries": return .green
        case "shopping": return .pink
        case "medical": return .red
        case "transport", "transfer", "car","travel": return .blue
        case "housing", "utilities": return .indigo
        case "entertainment", "telecom", "education", "kids", "sport": return .purple
        default: return .teal
        }
    }
}

struct TransactionRow: View {
    @AppStorage("fc_color_amounts") private var colorAmounts = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc15_mask_names") private var maskNames = false
    let tx: TransactionRecord
    @AppStorage("fc_hide_amounts") private var hidden = false

    var body: some View {
        let category = BillCategory.find(tx.categoryId)
        let title = maskNames || tx.merchant.isEmpty ? category.name : tx.merchant
        let subtitle = !maskNames && !hidden && !tx.note.isEmpty && tx.note != title ? tx.note : category.name
        let who = tx.isFamilyBill ? tx.paidByName : (model.scope == .all ? "个人" : "")
        let info = [tx.type == .refund ? "退款" : "", subtitle, who].filter { !$0.isEmpty && $0 != title }
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:6)) : AnyLayout(HStackLayout(spacing:12))
        layout {
            HStack(spacing:12) {
            MerchantBadge(tx: tx)
                .overlay(alignment: .bottomTrailing) {
                    if tx.isFamilyBill {
                        MemberAvatar(member: tx.paidByMemberId, name: tx.paidByName, size: 17)
                            .overlay(Circle().stroke(LedgerPalette.panel, lineWidth: 1.5))
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.body.weight(.medium)).lineLimit(stacked ? 2 : 1)
                    if tx.needsReview { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityLabel("待确认") }
                }
                if !info.isEmpty {
                    Text(info.joined(separator:" · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(stacked ? 2 : 1)
                }
            }
            }
            if !stacked { Spacer(minLength:0) }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 4) {
                Text(tx.amountLabel(hidden: hidden))
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(!hidden && colorAmounts ? LedgerPalette.transaction(tx.type) : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.65)
                if let checker = tx.pocketCheckerLabel, !hidden && !maskNames {
                    Text(checker + " 确认").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(tx.occurredDate, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.layoutPriority(1)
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
    @AppStorage("fc15_mask_names") private var maskNames = false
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
                            if let checker = tx.pocketCheckerLabel, !hideAmounts && !maskNames {
                                Text(tx.paidByName + " · " + checker + " 确认").font(.caption)
                            }
                            if let id = tx.duplicateOf {
                                Text("疑似重复，暂未计入。确认保留两笔，或删除本笔。").foregroundStyle(.orange)
                                if let old = viewModel.allMonthTransactions.first(where: { $0.id == id }) {
                                    Text("已有 " + old.merchant + " · " + old.amountLabel(hidden:hideAmounts) + " · " + old.occurredDate.formatted()).font(.caption)
                                    if let checker = old.pocketCheckerLabel, !hideAmounts && !maskNames {
                                        Text(old.paidByName + " · " + checker + " 确认").font(.caption)
                                    }
                                }
                            }
                            if tx.unresolvedTransfer {
                                Picker("转出", selection: Binding(get: { sources[tx.id] ?? tx.accountId ?? "" }, set: { sources[tx.id] = $0 })) {
                                    Text("请选择").tag("")
                                    ForEach(viewModel.visibleAccounts) { Text($0.account.name).tag($0.account.id) }
                                }
                                Picker("转入", selection: Binding(get: { targets[tx.id] ?? "" }, set: { targets[tx.id] = $0 })) {
                                    Text("请选择").tag("")
                                    ForEach(viewModel.visibleAccounts) { Text($0.account.name).tag($0.account.id) }
                                }
                            }
                            HStack(spacing: 8) {
                                Button(tx.duplicateOf == nil ? "确认无误" : "保留两笔") {
                                    viewModel.confirmReview(for: tx, source: sources[tx.id] ?? tx.accountId, target: targets[tx.id])
                                    guard viewModel.problem == nil else { return }
                                    reviews += 1
                                }
                                .buttonStyle(.borderedProminent)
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
