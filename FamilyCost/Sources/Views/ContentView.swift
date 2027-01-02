import SwiftUI

enum AppTab: Int, CaseIterable, Hashable {
    case bills = 0
    case accounts = 1
    case stats = 2
}

struct ImportedBills: View {
    @EnvironmentObject private var model:AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc15_mask_names") private var maskNames = false
    private let original:[TransactionRecord]
    @State private var readFailed = false
    @State private var rechecking:TransactionRecord?
    private func refreshReceipt() {
        do {
            rows = try DatabaseManager.shared.currentReceipt(original)
            readFailed = false
        } catch {
            readFailed = true
        }
    }
    @State private var rows:[TransactionRecord]
    init(rows:[TransactionRecord]) {
        original = rows
        _rows = State(initialValue:rows)
    }
    private var kept:[TransactionRecord] { rows.filter(\.includedInReceipt) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if readFailed {
                        Button("暂未更新，点此重试",systemImage:"arrow.clockwise",action:refreshReceipt)
                    }
                    ForEach(rows) { bill in
                        let title = maskNames ? BillCategory.find(bill.categoryId).name : bill.merchant
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(title).lineLimit(2)
                                Text(bill.occurredDate.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                                if !hidden && !maskNames, let checker = bill.pocketCheckerLabel {
                                    Text(bill.paidByName + " · " + checker + " 确认")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if bill.duplicateOf != nil && !bill.isDeleted {
                                    Text("疑似重复，未计入 · 请到「账单」待核对").font(.caption).foregroundStyle(.secondary)
                                } else if bill.requiresAccount && !bill.isDeleted {
                                    Text("待选账户，尚未入账").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(bill.amountLabel(hidden:hidden)).monospacedDigit()
                                .strikethrough(bill.isDeleted)
                            if bill.canRecheckPocket && !bill.isDeleted {
                                Menu {
                                    Button("重新核对") { rechecking = bill }.disabled(hidden)
                                    Button("删除账单",role:.destructive) { toggle(bill) }
                                } label: {
                                    Image(systemName:"ellipsis.circle").frame(minWidth:44,minHeight:44)
                                }.disabled(readFailed).accessibilityLabel("操作" + title)
                            } else {
                                Button(bill.isDeleted ? "恢复" : "撤销") { toggle(bill) }
                                    .buttonStyle(.borderless).frame(minWidth:44,minHeight:44)
                                    .disabled(readFailed)
                                    .accessibilityLabel((bill.isDeleted ? "恢复" : "撤销") + title)
                            }
                        }
                    }
                } header: {
                    Text("已记入 \(kept.count) 笔")
                    ForEach(ReceiptSummary.lines(kept,hidden:hidden),id:\.self) { line in Text(line) }
                } footer: {
                    if rows.contains(where:{ $0.canRecheckPocket }) {
                        Text("删除不会退回待核对。要更正成员或用途，请选「重新核对」。")
                    }
                }
            }
            .navigationTitle("本次记录").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
            .ledgerAlert(model)
        }
        .sheet(item:$rechecking,onDismiss:refreshReceipt) { PocketRecheck(original:$0) }
        .onChange(of:model.dataRevision,initial:true) { _,_ in
            refreshReceipt()
        }
    }
    private func toggle(_ row:TransactionRecord) {
        guard let i = rows.firstIndex(where:{ $0.id == row.id }) else { return }
        if row.isDeleted { model.restore(ids:[row.id]) }
        else {
            if model.applyBatch([row],change:.delete,showUndo:false) { rows[i].isDeleted = true }
            return
        }
        if let fresh = try? DatabaseManager.shared.transaction(id:row.id), fresh.ledgerId == row.ledgerId {
            rows[i] = fresh
        }
    }
}

extension EnvironmentValues {
    @Entry var appTabSelection: Binding<AppTab>? = nil
}

// Only attach this to surfaces without bill rows. Native list actions own horizontal drags on bills.
struct TabSwipeArea: ViewModifier {
    @Environment(\.appTabSelection) private var selection
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { drag in
                let offset = drag.translation
                guard let selection, abs(offset.width) > 56,
                      abs(offset.width) > 2 * abs(offset.height) else { return }
                let forward = (offset.width < 0) == (direction == .leftToRight)
                if let next = AppTab(rawValue: selection.wrappedValue.rawValue + (forward ? 1 : -1)) {
                    selection.wrappedValue = next
                }
            }
        )
    }
}

struct LedgerWidth: ViewModifier {
    @State private var margin: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(LedgerPalette.paper)
            .safeAreaPadding(.horizontal,margin)
            .onGeometryChange(for:CGFloat.self) { geometry in
                max(0,(geometry.size.width - 940) / 2)
            } action: { margin = $0 }
    }
}

private struct EntrySizing: PresentationSizing {
    let wide: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        if wide { return ProposedViewSize(width:840, height:610) }
        return PagePresentationSizing.page.proposedSize(for:root,context:context)
    }
}

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var viewModel: AppViewModel
    @Namespace private var tabNS
    @State private var walletVisit = 0
    @State private var selectedTab: AppTab = .bills
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("fc15_localOnly") private var localOnly = false
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var router = EntryRouter.shared
    @ObservedObject private var lock = AppLockManager.shared
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc_faceid_lock_enabled_v1") private var protected = false
    @State private var presenting: EntryRouter.Request?
    @State private var addTapTick = 0
    @State private var saveSuccessTick = 0

    @AppStorage("fc_theme_v13") private var theme = 0
    private var accentColor: Color { HomeLayout.tint(theme, dark: scheme == .dark) }

    private var syncPace: ForegroundSyncPace {
        guard scenePhase == .active else { return .paused }
        guard !lock.isLocked, !localOnly, viewModel.scope != .personal else { return .standard }
        if viewModel.reviewingPocket { return .inbox }
        return selectedTab == .bills && viewModel.sharedAccounts.contains { $0.account.isAlipayPocket }
            ? .ledger : .standard
    }

    private func poll(_ pace:ForegroundSyncPace) async {
        var checks = 0
        while let seconds = pace.seconds(after:checks) {
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            // Switching tabs cancels the timer, not an upload already in flight.
            await Task { await RemoteCloudSyncManager.shared.syncNow(reason:"定时拉取",foregroundPoll:true) }.value
            checks += 1
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            LedgerHomeView()
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.bills)

            AccountsView(active:selectedTab == .accounts)
                .id(walletVisit)
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.accounts)

            StatsView()
                .id(viewModel.scope)
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.stats)
        }
        .tabViewStyle(.tabBarOnly)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if viewModel.showsPocketUndo {
                    PocketUndoBanner()
                } else if let notice = viewModel.entryNotice {
                    SavedEntryBanner(receipt:notice)
                        .transition(.move(edge:.bottom).combined(with:.opacity))
                } else if let message = viewModel.undoToastMessage {
                    UndoBanner(message: message)
                }
                floatingTabBar
            }
            .animation(reduceMotion ? nil : .snappy,value:viewModel.entryNotice?.id)
            .frame(maxWidth:570)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .frame(maxWidth:.infinity)
            .background {
                LedgerPalette.paper.ignoresSafeArea(edges:.bottom)
            }
        }
        .task(id:syncPace) { await poll(syncPace) }
#if targetEnvironment(simulator) && FAMILY_TESTFLIGHT
        .task {
            // Only the disposable simulator preview harness passes this argument.
            switch UserDefaults.standard.string(forKey: "FCPreview") {
            case "accounts": selectedTab = .accounts
            case "stats": selectedTab = .stats
            case "entry": router.open("expense")
            case "pocket-notice-check":
                do { try await verifyPocketNoticeOnSimulator() }
                catch { preconditionFailure("Pocket notice fixture failed") }
            case "plan-check":
                // Disposable simulator fixtures only. Run even with the other ledger selected.
                viewModel.reload()
                guard let start = Calendar.current.dateInterval(of:.month,for:Date())?.start else { return }
                let prefs = UserDefaults.standard
                for item in viewModel.recurringItems where item.id.hasPrefix("rec_ci-") || item.id.hasPrefix("localplan_ci-") {
                    let target = item.id == "rec_ci-shared" ? "ci-shared" : "ci-private"
                    prefs.set(target,forKey:item.paymentAccountKey)
                    prefs.set(start,forKey:item.automaticStartKey)
                }
                viewModel.runScheduledBills()
                viewModel.runScheduledBills()
                viewModel.verifyTransferPlansOnSimulator()
            default: break
            }
        }
#endif
        .ledgerAlert(viewModel)
        .onChange(of:selectedTab) { _, tab in
            if tab != .accounts { walletVisit += 1 }
        }
        .onChange(of:viewModel.scope) { walletVisit += 1 }
        .onChange(of:viewModel.jumpToBill) { if viewModel.jumpToBill != nil { selectedTab = .bills } }
        .onChange(of: hidden) { WidgetSnapshot.refresh(scope:viewModel.scope) }
        .onChange(of: protected) { WidgetSnapshot.refresh(scope:viewModel.scope) }
        .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in
            viewModel.reload()
            viewModel.runScheduledBills()
            Task { await PocketReminder.shared.refresh() }
            WidgetSnapshot.refresh(scope:viewModel.scope)
        }
        .onChange(of: router.request?.id, initial: true) { deliverRequest() }
        .onChange(of: lock.isLocked) {
            if lock.isLocked { presenting = nil } else { deliverRequest() }
        }
        .sheet(item: $presenting) { request in
            if request.mode == "familyExpense" {
                if !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
                   let row = try? DatabaseManager.shared.transaction(id:request.text), row.isFamilyBill {
                    TransactionDetail(tx:row)
                } else {
                    NavigationStack {
                        ContentUnavailableView("这笔家庭支出已不可用",systemImage:"receipt")
                            .toolbar { Button("关闭") { presenting = nil } }
                    }
                }
            } else if request.mode == "pocket" { PocketReview() }
            else if request.mode == "ask" { AskLedger(initial: request.text) }
            else {
                QuickAddTransactionSheet(
                    initialScope: viewModel.scope,
                    preset: request.mode == "income" ? .income : .expense, spoken: request.text,
                    onSaved: { saveSuccessTick += 1 }
                )
                .presentationSizing(EntrySizing(wide:horizontalSize == .regular && !typeSize.isAccessibilitySize))
                .presentationDragIndicator(.visible).presentationCornerRadius(26)
            }
        }
        .environment(\.appTabSelection, $selectedTab)
        .environment(\.ledgerAccent,accentColor)
        .tint(accentColor)
        .sensoryFeedback(.warning, trigger: viewModel.undoIDs) { _, next in !next.isEmpty }
        .sensoryFeedback(.selection, trigger: selectedTab)
        .sensoryFeedback(.impact(weight: .medium), trigger: addTapTick)
        .sensoryFeedback(.success, trigger: viewModel.entryNotice?.id) { _,next in
            next != nil && viewModel.entryNotice?.first.canRecheckPocket == true
        }
        .sensoryFeedback(.success, trigger: saveSuccessTick)
    }

    private func deliverRequest() {
        guard !lock.isLocked, let next = router.request else { return }
        if next.mode == "familyExpense", !UserDefaults.standard.bool(forKey:"fc15_localOnly") {
            selectedTab = .bills
            if viewModel.scope == .personal { viewModel.scope = .family }
        }
        if next.mode == "expense", let book = next.book {
            if book == "family" && UserDefaults.standard.bool(forKey:"fc15_localOnly") {
                router.request = nil
                viewModel.problem = "仅本机模式下无法打开家庭账本"
                return
            }
            if book == "family" { viewModel.scope = .family }
            if book == "personal" { viewModel.scope = .personal }
        }
        presenting = next
        router.request = nil
    }

    private var floatingTabBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                tabButton(.bills, title: "账单", icon: "list.bullet.rectangle")
                tabButton(.accounts, title: "账户", icon: "creditcard")
                tabButton(.stats, title: "统计", icon: "chart.bar")
            }
            .padding(5)
            .modifier(NavigationMaterial())
            .modifier(TabSwipeArea())
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selectedTab)

            PressToSpeak(tint:accentColor, ink:scheme == .dark ? .black : .white) {
                addTapTick += 1
                router.open("expense")
            }
        }
    }

    private func tabButton(_ tab: AppTab, title: String, icon: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84)) {
                if tab == .accounts && active { walletVisit += 1 }
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .background {
                if active {
                    Capsule()
                        .fill(accentColor.opacity(0.13))
                        .matchedGeometryEffect(id: "floatingTabPill", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}


private struct NavigationMaterial: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(LedgerPalette.panel,in:Capsule())
            .overlay { Capsule().strokeBorder(Color(.separator).opacity(0.38),lineWidth:0.6).allowsHitTesting(false) }
            .shadow(color:.black.opacity(0.10),radius:10,y:3)
    }
}

struct SavedEntryBanner: View {
    @EnvironmentObject private var model:AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    let receipt:EntryNotice
    var allowJump = true
    @State private var editing: TransactionRecord?
    @State private var reviewing = false
    @State private var assigning = false
    @State private var confirmAll = false
    @State private var confirmDelete = false
    private var total:String {
        let lines = ReceiptSummary.lines(receipt.rows,hidden:hidden)
        return lines.count == 1 ? lines[0] : lines.isEmpty ? "尚未入账" : "多种收支 · 查看明细"
    }
    var body:some View {
        let first = receipt.first
        let count = receipt.rows.count
        let pending = receipt.rows.filter { !$0.includedInReceipt }.count
        let title = first.type == .transfer ? "转账" : BillCategory.find(first.categoryId).name
        let elsewhere = !Calendar.current.isDate(first.occurredDate,equalTo:model.selectedMonth,toGranularity:.month)
        HStack(spacing:10) {
            Image(systemName:pending == 0 ? "checkmark.circle.fill" : "tray").foregroundStyle(.tint)
            VStack(alignment:.leading,spacing:1) {
                if pending > 0 {
                    Text("已入账 \(count-pending) 笔 · 待核对 \(pending) 笔").font(.caption)
                    Text(pending == count ? "待选账户" : total).font(.subheadline.bold().monospacedDigit())
                } else {
                    Text((first.isFamilyBill ? "家庭" : "我的") + " · " + (count == 1 ? title : "已录入 \(count) 笔"))
                        .font(.caption).lineLimit(1)
                    if count == 1 { Text(first.amountLabel(hidden:hidden)).font(.subheadline.bold().monospacedDigit()) }
                    else { Text(total).font(.subheadline.bold().monospacedDigit()).lineLimit(1) }
                }
            }.minimumScaleFactor(0.6)
            Spacer(minLength:0)
            if allowJump && elsewhere && count == 1 && pending == 0 {
                Button("查看" + first.occurredDate.formatted(.dateTime.month(.wide))) {
                    model.selectedMonth = first.occurredDate
                    model.reload()
                    model.jumpToBill = first.id
                }.frame(minHeight:44)
            }
            if count == 1 && pending == 0 {
                if first.canRecheckPocket {
                    Button("重新核对") { editing = first }.frame(minHeight:44).disabled(hidden)
                    Button { model.editingNotice = receipt.id; confirmDelete = true } label: {
                        Image(systemName:"trash").frame(width:44,height:44)
                    }.accessibilityLabel("删除账单")
                    .confirmationDialog("删除这笔账单？通知不会退回待核对。",isPresented:$confirmDelete,titleVisibility:.visible) {
                        Button("删除账单",role:.destructive) { model.undoEntry(receipt) }
                    }
                    .onChange(of:confirmDelete) { _,open in if !open { model.editingNotice = nil } }
                } else {
                    Button("编辑") { editing = first }.frame(minHeight:44)
                    Button("撤销") { model.undoEntry(receipt) }.frame(minHeight:44)
                }
            } else {
                if receipt.rows.contains(where:{ $0.requiresAccount }) {
                    Button("立即核对") {
                        model.editingNotice = receipt.id
                        model.reload()
                        assigning = true
                    }.frame(minHeight:44)
                } else {
                    Button("查看本次") { model.editingNotice = receipt.id; reviewing = true }.frame(minHeight:44)
                }
                let pocket = receipt.rows.contains { $0.canRecheckPocket }
                let action = (pocket ? "删除 " : "撤销 ") + "\(count) 笔"
                Button(action) { model.editingNotice = receipt.id; confirmAll = true }.frame(minHeight:44)
                    .confirmationDialog(pocket ? "删除这 \(count) 笔账单？通知不会退回待核对。" : "撤销本次新增的 \(count) 笔账单？", isPresented:$confirmAll,titleVisibility:.visible) {
                        Button(action,role:.destructive) { model.undoEntry(receipt) }
                    }
                    .onChange(of:confirmAll) { _, flag in
                        if !flag && model.editingNotice == receipt.id { model.editingNotice = nil }
                    }
            }
        }.buttonStyle(.borderless).font(.subheadline.weight(.semibold))
        .sheet(isPresented:$assigning,onDismiss:{
            if model.editingNotice == receipt.id { model.editingNotice = nil }
            guard model.entryNotice?.id == receipt.id else { return }
            model.reload()
            model.announceEntries(receipt.rows.map(\.id))
        }) {
            PendingReviewSheet(pocketCount:.constant(0),refresh:{},receiptIDs:Set(receipt.rows.filter(\.requiresAccount).map(\.id)))
        }
        .sheet(isPresented:$reviewing,onDismiss:{
            if model.editingNotice == receipt.id { model.editingNotice = nil }
            if model.entryNotice?.id == receipt.id { model.entryNotice = nil }
        }) { ImportedBills(rows:receipt.rows) }
        .sheet(item:$editing) { row in
            if row.canRecheckPocket { PocketRecheck(original:row) } else { EditTransactionSheet(tx:row) }
        }
        .onChange(of:editing?.id) { _, id in
            model.editingNotice = id == nil ? nil : receipt.id
            if id == nil && model.entryNotice?.id == receipt.id { model.entryNotice = nil }
        }
        .onDisappear { if model.editingNotice == receipt.id { model.editingNotice = nil } }
        .padding(.horizontal,14).padding(.vertical,3)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
    }
}

struct UndoBanner: View {
    @EnvironmentObject private var model: AppViewModel
    let message: String

    var body: some View {
        HStack {
            Text(message).lineLimit(1)
            Spacer()
            Button("撤销") { model.undoLastDelete() }.fontWeight(.semibold)
        }
        .font(.subheadline)
        .padding(.horizontal)
        .frame(minHeight: 46)
        .background(.regularMaterial, in: Capsule())
    }
}

struct LedgerScopePicker: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        Picker("账本范围", selection: $model.scope) {
            ForEach(ViewScope.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

struct LedgerMonthPicker: View {
    var compact = false
    var arrows = true
    var chosen: Binding<Date?>? = nil
    @State private var expanded = true
    @EnvironmentObject private var model: AppViewModel
    @State private var showingPicker = false
    @State private var year = 0
    @State private var month = 1

    var body: some View {
        HStack(spacing: 0) {
            if arrows {
            Button { model.shiftMonth(by: -1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel("上个月")
            }
            Button {
                let calendar = Calendar.current
                year = calendar.component(.year, from: model.selectedMonth)
                month = calendar.component(.month, from: model.selectedMonth)
                showingPicker = true
            } label: {
                HStack(spacing: 5) {
                    Text(compact && Calendar.current.isDate(model.selectedMonth, equalTo: Date(), toGranularity: .year)
                         ? model.selectedMonth.formatted(.dateTime.month(.wide)) : model.selectedMonthTitle)
                        .font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    Image(systemName: "chevron.down").font(.caption)
                }
                .frame(minHeight: 44)
            }
            if arrows {
            Button { model.shiftMonth(by: 1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel("下个月")
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingPicker) {
            NavigationStack {
                ScrollView {
                if let chosen {
                    CalendarPanel(rows:model.transactions,month:model.selectedMonth,chosen:chosen,expanded:$expanded)
                        .padding(.horizontal)
                        .onChange(of:chosen.wrappedValue) { showingPicker = false }
                }
                HStack {
                    Picker("年份", selection: $year) {
                        ForEach(years, id: \.self) { Text(String($0) + "年").tag($0) }
                    }
                    Picker("月份", selection: $month) {
                        ForEach(1...12, id: \.self) { Text("\($0)月").tag($0) }
                    }
                }
                .pickerStyle(.wheel).frame(height:180).clipped()
                }
                .scrollBounceBehavior(.basedOnSize)
                .navigationTitle("选择月份")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("回到本月") { select(Date()) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            if let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: 1)) {
                                select(date)
                            }
                        }
                    }
                }
            }
            .presentationDetents(compact ? [.large] : [.medium,.large])
        }
    }

    private var years: ClosedRange<Int> {
        let current = Calendar.current.component(.year, from: Date())
        let selected = Calendar.current.component(.year, from: model.selectedMonth)
        return min(current - 100, selected)...max(current + 5, selected)
    }

    private func select(_ date: Date) {
        model.selectedMonth = date
        model.reload()
        showingPicker = false
    }
}

extension View {
    @MainActor func ledgerAlert(_ model: AppViewModel) -> some View {
        alert("操作未完成", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("知道了") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }
}

enum ReceiptSummary {
    static func lines(_ rows:[TransactionRecord],hidden:Bool) -> [String] {
        TransactionType.allCases.compactMap { type in
            let group = rows.filter { $0.includedInReceipt && $0.type == type }
            guard !group.isEmpty else { return nil }
            return type.displayName + " " + MoneyFormat.display(group.reduce(0) { $0 + $1.amountCents },hidden:hidden)
        }
    }
}
