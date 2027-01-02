import Combine
import Foundation

struct EntryNotice: Identifiable {
    let id = UUID()
    let rows: [TransactionRecord]
    var first:TransactionRecord { rows[0] }
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var problem: String?
    private func attempt<T>(_ operation: () throws -> T) -> T? {
        problem = nil
        do { return try operation() }
        catch { problem = error.localizedDescription; return nil }
    }
    private func change(_ operation: () throws -> TransactionRecord?) -> TransactionRecord? {
        attempt {
            guard let result = try operation() else { throw LedgerError("账单已变更，请刷新") }
            return result
        }
    }
    private func write(_ operation: () throws -> Void) -> Bool {
        attempt { try operation(); return true } ?? false
    }
    private func cents(_ amount: Double) -> Int? {
        guard amount.isFinite, abs(amount) < 10_000_000_000 else { problem = "金额不合法"; return nil }
        return NSDecimalNumber(decimal: Decimal(amount) * 100).rounding(accordingToBehavior:
            NSDecimalNumberHandler(roundingMode: .plain, scale: 0, raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false)).intValue
    }
    @Published var scope: ViewScope = .all {
        didSet {
            guard scope != oldValue else { return }
            entryNotice = nil
            undoToastMessage = nil
            undoIDs = []
            UserDefaults.standard.set(scope.rawValue,forKey:"fc15_active_ledger")
            refreshFamilyReview()
            fetchTags()
            WidgetSnapshot.refresh(scope:scope)
        }
    }
    var visibleAccounts: [AccountBalanceSummary] {
        accountSummaries.filter { scope.includes($0.account.scope) }
    }
    private func fetchTags() {
        eventTagSummaries = (try? DatabaseManager.shared.fetchEventTagSummaries(scope:scope)) ?? []
    }
    @Published var selectedMonth: Date = Date()
    @Published private(set) var dataRevision = 0
    @Published var allMonthTransactions: [TransactionRecord] = []
    @Published private(set) var familyReviewRows: [TransactionRecord] = []
    private var reviewLoad: Task<Void,Never>?
    func pendingFamily(_ threshold:Int) -> [TransactionRecord] {
        guard scope != .personal else { return [] }
        return familyReviewRows.filter { $0.amountCents >= threshold * 100 }
    }
    private func refreshFamilyReview() {
        reviewLoad?.cancel()
        guard scope != .personal else { familyReviewRows = []; return }
        reviewLoad = Task {
            let rows = await Task.detached(priority:.utility) { () -> [TransactionRecord]? in
                let now = Date()
                guard let start = Calendar.current.date(byAdding:.day,value:-90,to:now) else { return nil }
                let db = DatabaseManager.shared
                let me = db.currentMemberId
                return try? db.fetchTransactions(scope:.family,interval:DateInterval(start:start,end:now.addingTimeInterval(1)))
                    .filter { $0.type == .expense && $0.partnerAckBy.isEmpty && $0.paidByMemberId != me }
            }.value
            if !Task.isCancelled, let rows { familyReviewRows = rows }
        }
    }
    @Published var archivedAccounts: [AccountBalanceSummary] = []
    @Published var accountSummaries: [AccountBalanceSummary] = []
    @Published var merchantRules: [MerchantRule] = []
    @Published var recurringItems: [RecurringItem] = []
    @Published var savingsGoals: [SavingsGoal] = []
    @Published private(set) var personalGoals: [SavingsGoal] = []
    @Published var eventTagSummaries: [EventTagSummary] = []
    @Published private var allPendingReviews: [TransactionRecord] = []
    @Published private(set) var reviewOriginals: [String:TransactionRecord] = [:]
    var pendingReviewTransactions: [TransactionRecord] {
        switch scope {
        case .all: return allPendingReviews
        case .family: return allPendingReviews.filter { $0.ledgerId == DatabaseManager.familyLedgerID }
        case .personal: return allPendingReviews.filter { $0.ledgerId == DatabaseManager.personalLedgerID }
        }
    }
    @Published var lastMonthFamilyExpenseCents: Int = 0
    @Published var familyBudgetCents: Int = 0
    @Published var syncBannerText: String?
    @Published var memberName: String = DatabaseManager.shared.currentMemberName
    @Published var remoteConfig: RemoteSyncConfig = RemoteCloudSyncManager.shared.loadConfig()
    @Published var remoteStatusText: String = "未配置云同步（配置后支持双方 4G/5G 实时同步）"
    @Published var remoteConnected: Bool = false
    @Published private(set) var familySyncIssue: FamilySyncIssue?
    var familySyncFailed: Bool { familySyncIssue != nil }
    @Published var pendingUploads = 0
    @Published var undoToastMessage: String?
    @Published private(set) var undoIDs: [String] = []

    private var cancellables: Set<AnyCancellable> = []
    @Published var reviewingPocket = false
    private var toastDismissTask: Task<Void, Never>?
    private var ignoreTask: Task<Void,Never>?
    @Published private(set) var stagedIgnores = [PocketNotice]()

    var showsPocketUndo:Bool {
        scope != .personal && !UserDefaults.standard.bool(forKey:"fc15_localOnly") && !stagedIgnores.isEmpty
    }

    // The deadline belongs to the app, not a sheet. Undo only drops the local
    // intention, never writes back an old snapshot over a family decision.
    func stagePocketIgnore(_ rows:[PocketNotice]) {
        guard !rows.isEmpty, scope != .personal, !UserDefaults.standard.bool(forKey:"fc15_localOnly") else { return }
        let ids = Set(stagedIgnores.map(\.id))
        stagedIgnores += rows.filter { !ids.contains($0.id) }
        ignoreTask?.cancel()
        ignoreTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.stagedIgnores
            if !UserDefaults.standard.bool(forKey:"fc15_localOnly") && !snapshot.isEmpty {
                do {
                    try DatabaseManager.shared.ignorePocketNotices(snapshot)
                    self.triggerRemoteSync(reason:"小荷包通知已忽略")
                } catch { self.problem = error.localizedDescription }
            }
            self.stagedIgnores = []
            NotificationCenter.default.post(name:.pocketInboxChanged,object:nil)
        }
        NotificationCenter.default.post(name:.pocketInboxChanged,object:nil)
    }

    func undoPocketIgnore() {
        ignoreTask?.cancel()
        ignoreTask = nil
        stagedIgnores = []
        NotificationCenter.default.post(name:.pocketInboxChanged,object:nil)
    }

    init() {
        do { try PendingHoldingMove.recover() } catch { problem = error.localizedDescription }
        let defaults = UserDefaults.standard
        if defaults.object(forKey:"fc_start_ledger") == nil {
            defaults.set(defaults.bool(forKey:"fc15_localOnly") ? ViewScope.personal.rawValue : "",forKey:"fc_start_ledger")
        }
        let preference = defaults.string(forKey:"fc_start_ledger") ?? ""
        let last = defaults.string(forKey:"fc15_active_ledger") ?? ""
        if let saved = ViewScope(rawValue:preference.isEmpty ? last : preference) { scope = saved }
        NotificationCenter.default.publisher(for: .familyCostDataDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reload()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .familyCostSyncStatusDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    let cfg = RemoteCloudSyncManager.shared.loadConfig()
                    let lanConnected = !MultipeerSyncManager.shared.connectedPeerNames.isEmpty
                    let lanText = MultipeerSyncManager.shared.lastEventText
                    let nasConnected = await RemoteCloudSyncManager.shared.isConnected
                    let issue = await RemoteCloudSyncManager.shared.lastIssue
                    let visible = cfg.needsReviewRetry(nasFailed:issue != nil,lanConnected:lanConnected) ? issue : nil
                    if self?.familySyncIssue != visible { self?.familySyncIssue = visible }
                    self?.pendingUploads = (try? DatabaseManager.shared.pendingNASCount()) ?? self?.pendingUploads ?? 0
                    let nasText = await RemoteCloudSyncManager.shared.lastStatusText

                    switch cfg.syncMode {
                    case .offline:
                        self?.remoteConnected = false
                        self?.remoteStatusText = "仅保存在本机，未开启家庭同步"
                    case .localWifi:
                        self?.remoteConnected = lanConnected
                        self?.remoteStatusText = lanText
                    case .nasCloud:
                        self?.remoteConnected = nasConnected
                        self?.remoteStatusText = nasText
                    case .hybrid:
                        self?.remoteConnected = nasConnected || lanConnected
                        if lanConnected && nasConnected {
                            self?.remoteStatusText = "双模在线（同 Wi-Fi + NAS 已同步）"
                        } else if lanConnected {
                            self?.remoteStatusText = lanText
                        } else {
                            self?.remoteStatusText = nasText
                        }
                    }
                }
            }
            .store(in: &cancellables)
    }

    func updateMemberName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        DatabaseManager.shared.currentMemberName = trimmed
        memberName = trimmed
    }

    func saveRemoteConfigAndSync(_ config: RemoteSyncConfig) {
        remoteConfig = config
        Task {
            await RemoteCloudSyncManager.shared.saveConfig(config)
            await RemoteCloudSyncManager.shared.syncNow(reason: "手动同步")
            reload()
        }
    }

    func triggerRemoteSync(reason: String = "手动同步") {
        Task {
            await RemoteCloudSyncManager.shared.syncNow(reason: reason)
            reload()
        }
    }

    func refreshFromCloud() async {
        await Task { await RemoteCloudSyncManager.shared.syncNow(reason: "下拉刷新") }.value
        reload()
    }

    func shiftMonth(by delta: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: delta, to: selectedMonth) {
            selectedMonth = next
            reload()
        }
    }

    var selectedMonthTitle: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: selectedMonth)
    }

    var transactions: [TransactionRecord] {
        transactions(for: scope)
    }

    func transactions(for targetScope: ViewScope) -> [TransactionRecord] {
        switch targetScope {
        case .family:
            return allMonthTransactions.filter { $0.ledgerId == DatabaseManager.familyLedgerID }
        case .personal:
            return allMonthTransactions.filter { $0.ledgerId == DatabaseManager.personalLedgerID }
        case .all:
            return allMonthTransactions
        }
    }

    func totalExpenseCents(for targetScope: ViewScope) -> Int {
        let list = transactions(for: targetScope)
        return list.reduce(0) { $0 + $1.netCost }
    }

    func totalIncomeCents(for targetScope: ViewScope) -> Int {
        transactions(for: targetScope).filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
    }

    var totalExpenseCents: Int {
        totalExpenseCents(for: scope)
    }

    var totalIncomeCents: Int {
        totalIncomeCents(for: scope)
    }

    var sharedAccounts: [AccountBalanceSummary] {
        accountSummaries.filter { $0.account.scope == .shared }
    }

    var privateAccounts: [AccountBalanceSummary] {
        accountSummaries.filter { $0.account.scope == .private }
    }

    var sharedTotalCents: Int {
        sharedAccounts.reduce(0) { $0 + $1.currentBalanceCents }
    }

    var privateTotalCents: Int {
        privateAccounts.reduce(0) { $0 + $1.currentBalanceCents }
    }

    var monthlyFixedCostCents: Int {
        recurringItems.filter { !$0.personal && !$0.isTransfer && $0.period(in: selectedMonth) != nil }
            .reduce(0) { $0 + $1.monthlyEquivalentCents }
    }

    var visiblePlans: [RecurringItem] {
        recurringItems.filter { scope.matches(family: !$0.personal) }
    }

    var familyHealthInsight: FamilyHealthInsight {
        let thisExp = totalExpenseCents(for: .family)
        let lastExp = lastMonthFamilyExpenseCents
        let fixed = monthlyFixedCostCents

        let cal = Calendar.current
        let range = cal.range(of: .day, in: .month, for: selectedMonth) ?? 1..<31
        let todayDay = cal.isDate(selectedMonth, equalTo: Date(), toGranularity: .month)
            ? max(1, cal.component(.day, from: Date()))
            : range.count
        let daysLeft = max(1, range.count - todayDay + 1)
        let remainingBudget = max(0, familyBudgetCents - thisExp)
        let dailyRemaining = remainingBudget / daysLeft

        let famExpenses = transactions(for: .family).filter { $0.type == .expense || $0.type == .refund || $0.feeCents > 0 }
        let grouped = Dictionary(grouping: famExpenses, by: \.costCategory)
            .map { (BillCategory.find($0.key).name, $0.value.reduce(0) { $0 + $1.netCost }) }
            .sorted { $0.1 > $1.1 }
        let topName = grouped.first?.0 ?? "暂无支出"
        let topCents = grouped.first?.1 ?? 0

        let headline: String
        if lastExp > 0 {
            let diff = thisExp - lastExp
            if diff <= 0 {
                headline = "本月家庭净支出比上月节省了 \(MoneyFormat.yuan(fromCents: abs(diff)))"
            } else {
                headline = "本月家庭净支出比上月多花 \(MoneyFormat.yuan(fromCents: diff))"
            }
        } else if familyBudgetCents <= 0 {
            headline = "尚未设置家庭月预算"
        } else if thisExp > familyBudgetCents {
            headline = "本月家庭支出已超出预算 \(MoneyFormat.yuan(fromCents: thisExp - familyBudgetCents))"
        } else {
            headline = "家庭预算健康，剩余天数日均可花 \(MoneyFormat.yuan(fromCents: dailyRemaining))"
        }

        return FamilyHealthInsight(
            thisMonthExpenseCents: thisExp,
            lastMonthExpenseCents: lastExp,
            fixedMonthlyCents: fixed,
            dailyRemainingCents: dailyRemaining,
            topCategoryName: topName,
            topCategoryCents: topCents,
            summaryHeadline: headline
        )
    }

    func reload() {
        let db = DatabaseManager.shared
        do {
        allMonthTransactions = try db.fetchTransactions(scope: .all, month: selectedMonth)
        refreshFamilyReview()
        let accounts = WalletPrefs.sorted(try db.fetchAccountBalanceSummaries())
        let archived = WalletPrefs.archived
        accountSummaries = accounts.filter { !archived.contains($0.id) }
        archivedAccounts = accounts.filter { archived.contains($0.id) }
        merchantRules = try db.fetchAllMerchantRules()
        recurringItems = try db.fetchRecurringItems()
        savingsGoals = try db.fetchSavingsGoals()
        personalGoals = (try? readPrivateGoals()) ?? []
        eventTagSummaries = try db.fetchEventTagSummaries(scope:scope)
        allPendingReviews = try db.fetchPendingReviewTransactions()
        reviewOriginals = try db.reviewOriginals(allPendingReviews)

        if let prevMonth = Calendar.current.date(byAdding: .month, value: -1, to: selectedMonth) {
            let prevTxs = try db.fetchTransactions(scope: .family, month: prevMonth)
            lastMonthFamilyExpenseCents = prevTxs.reduce(0) { $0 + $1.netCost }
        }

        let ledgers = try db.fetchLedgers()
        if
           let family = ledgers.first(where: { $0.id == DatabaseManager.familyLedgerID }) {
            familyBudgetCents = family.monthlyBudgetCents
        }
        if !stagedIgnores.isEmpty {
            let pending = try db.pendingPocketNotices()
            stagedIgnores = stagedIgnores.filter { pending.contains($0) }
        }
        pendingUploads = try db.pendingNASCount()
        dataRevision += 1
        WidgetSnapshot.refresh(scope:scope)
        } catch { problem = "读取账本失败：" + error.localizedDescription }
    }

    @discardableResult
    func addManualTransaction(
        merchant: String,
        note: String = "",
        eventTag: String = "",
        amountYuan: Double,
        type: TransactionType,
        categoryId: String,
        ledgerId: String,
        account: Account?,
        target: String? = nil,
        fee: Int = 0,
        refundOf: String? = nil,
        date: Date = Date(),
        recordID: String = UUID().uuidString,
        attachment: Data? = nil
    ) -> Bool {
        guard let cents = cents(amountYuan), cents > 0 else { problem = "请填写有效金额"; return false }
        let now = Int64(date.timeIntervalSince1970)
        let db = DatabaseManager.shared

        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayMerchant = cleanMerchant.isEmpty ? BillCategory.find(categoryId).name : cleanMerchant
        var record = TransactionRecord(
            id: recordID,
            ledgerId: ledgerId,
            accountId: account?.id,
            targetAccountId: target,
            type: type,
            amountCents: cents,
            categoryId: categoryId,
            merchant: displayMerchant,
            note: cleanNote,
            occurredAt: now,
            paidByMemberId: db.currentMemberId,
            paidByName: db.currentMemberName,
            paymentLabel: account?.name ?? "手动记账",
            fingerprint: "\(now / 60)_\(cents)_\(BillResolver.normalizeMerchantKey(displayMerchant))",
            isDeleted: false,
            movedOutOfFamilyAt: nil,
            eventTag: eventTag.trimmingCharacters(in: .whitespacesAndNewlines),
            partnerAckBy: "",
            partnerComment: "",
            needsReview: false,
            updatedAt: Int64(Date().timeIntervalSince1970)
        )
        record.feeCents = type == .transfer ? fee : 0
        record.refundOf = type == .refund ? refundOf : nil
        if let attachment {
            do { try LocalMedia.save(attachment, id: record.id) }
            catch { problem = "无法保存附件，请重试"; return false }
        }
        guard let result = attempt({ try db.insertTransaction(record, manual: true) }) else {
            if attachment != nil { try? LocalMedia.save(nil, id: record.id) }
            return false
        }
        if result.record.ledgerId == DatabaseManager.familyLedgerID {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(result.record) }
            triggerRemoteSync(reason: "手动记账")
        }
        reload()
        return true
    }

    func toggleLedger(for tx: TransactionRecord) {
        if let updated = change({ try DatabaseManager.shared.toggleTransactionLedger(id: tx.id, expectedLedger: tx.ledgerId) }) {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
            triggerRemoteSync(reason: "切换账本")
            reload()
        }
    }

    func saveEdit(original: TransactionRecord, draft: TransactionRecord, remember: Bool) -> Bool {
        guard let updated = attempt({
            try DatabaseManager.shared.saveEdit(original: original, draft: draft, remember: remember)
        }) else { return false }
        if original.needsReview { DatabaseManager.shared.notifyFamilyExpenses([updated]) }
        if updated.ledgerId == DatabaseManager.familyLedgerID || original.ledgerId == DatabaseManager.familyLedgerID {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
            triggerRemoteSync(reason: "编辑账单")
        }
        reload()
        return true
    }

    func acknowledgeTransaction(_ tx: TransactionRecord, comment: String) {
        let me = DatabaseManager.shared.currentMemberName
        if let updated = change({ try DatabaseManager.shared.acknowledgeTransaction(id: tx.id, memberName: me, comment: comment) }) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                triggerRemoteSync(reason: "伴侣已阅互动")
            }
            reload()
        }
    }

    func confirmReview(for tx:TransactionRecord, source:String? = nil, target:String? = nil, remember:Bool = false) {
        if let updated = change({ try DatabaseManager.shared.confirmTransactionReview(id:tx.id,source:source,target:target,expected:tx) }) {
            DatabaseManager.shared.notifyFamilyExpenses([updated])
            if remember, tx.requiresAccount, let id = updated.accountId {
                UserDefaults.standard.set(id,forKey:tx.accountPreference)
            }
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                triggerRemoteSync(reason: "确认待审账单")
            }
            reload()
        }
    }

    // MARK: - Recurring Fixed Costs / Subscriptions Radar

    func addRecurringItem(name: String, cents: Int, cycle: RecurringCycle, billingDay: Int, billingMonth: Int,
                          categoryId: String, personal: Bool, first: Date, installments: Int?,
                          accountID:String, automatic:Bool, transferTo:String? = nil,
                          replacing old:RecurringItem? = nil) -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let moving = transferTo != nil
        guard moving == (categoryId == "transfer"), !title.isEmpty,
              (1..<1_000_000_000_000).contains(cents), (1...31).contains(billingDay),
              (1...12).contains(billingMonth), scope.matches(family: !personal),
              installments.map({ cycle == .monthly && (1...600).contains($0) }) ?? true else {
            problem = "请检查名称、账本、金额和期数"
            return false
        }
        let month = ScheduleMath.monthIndex(first)
        if let old {
            guard deferredMonths[old.id]?.isEmpty != false else {
                problem = "请先处理待核对期次，再调整计划"
                return false
            }
            guard visiblePlans.contains(old), old.isTransfer == moving, old.personal == personal, old.cycle == cycle,
                  month >= ScheduleMath.monthIndex(Date()),
                  let states = attempt({ try DatabaseManager.shared.paymentStates([old],in:Date()) }),
                  (month > ScheduleMath.monthIndex(Date()) || states[old.id] == nil || states[old.id] == .pending)
            else { problem = "本期已变更，请重新核对后调整后续计划"; return false }
        }
        guard !recurringItems.contains(where: {
            $0.id != old?.id && $0.personal == personal && $0.amountCents == cents &&
            $0.isTransfer == moving && (moving
                ? ($0.transferFromID == accountID && $0.transferToID == transferTo && $0.billingDay == billingDay)
                : $0.name == title) &&
            !$0.ended(on:first) && ($0.annualMonth == nil || cycle == .monthly || $0.annualMonth == billingMonth)
        }) else {
            problem = moving ? "已有同日、同金额、同方向的转账计划，请先核对。"
                             : "此账本已有同名同金额的计划。若是另一笔，请用不同的名称区分。"
            return false
        }
        let base = (personal ? "localplan_" : "rec_") + UUID().uuidString
        let item = RecurringItem(
            id: ScheduleMath.planID(base: base, first: month, count: installments,
                                    annualMonth: cycle == .yearly ? billingMonth : nil),
            name: title,
            amountCents: cents,
            cycle: cycle,
            billingDay: min(max(billingDay, 1), 31),
            categoryId: categoryId,
            ownerName: DatabaseManager.shared.currentMemberName,
            isDeleted: false,
            updatedAt: Int64(Date().timeIntervalSince1970),
            firstMonth: month, installmentCount: installments,
            transferFromID:moving ? accountID : nil, transferToID:transferTo
        )
        guard availableForPlan(item, accountID) else { return false }
        guard write({ try DatabaseManager.shared.saveRecurringItem(item,replacing:old) }) else { return false }
        old?.forgetAutomation()
        setPlanPreferences(item, accountID:accountID, automatic:automatic)
        if !personal { triggerRemoteSync(reason: old == nil ? "新增定期计划" : "调整定期计划") }
        reload()
        runScheduledBills()
        return true
    }

    func planAccounts(personal:Bool) -> [Account] {
        let ledger = personal ? DatabaseManager.personalLedgerID : DatabaseManager.familyLedgerID
        return accountSummaries.map(\.account).filter {
            !$0.isDeleted && $0.ledgerId == ledger && $0.scope == (personal ? .private : .shared)
        }
    }

    func planPair(_ item:RecurringItem) -> (from:Account,to:Account)? {
        guard item.hasTransferPair,
              let from = accountSummaries.first(where:{ $0.id == item.transferFromID })?.account,
              let to = accountSummaries.first(where:{ $0.id == item.transferToID })?.account,
              item.accepts(from), item.accepts(to) else { return nil }
        return (from,to)
    }

    func repairTransfer(_ item:RecurringItem,from:String,to:String) -> Bool {
        guard visiblePlans.contains(item), item.isTransfer, planPair(item) == nil else {
            problem = "计划已变更，请重新打开。"
            return false
        }
        guard write({ try DatabaseManager.shared.repairTransfer(item,from:from,to:to) }) else { return false }
        if !item.personal { triggerRemoteSync(reason:"更新转账账户") }
        reload()
        return true
    }

    private func availableForPlan(_ item:RecurringItem, _ id:String) -> Bool {
        if item.isTransfer {
            guard id == item.transferFromID, planPair(item) != nil else {
                problem = "请选择同一账本内两个不同的可用账户。"
                return false
            }
            return true
        }
        if id.isEmpty || accountSummaries.contains(where:{ $0.id == id && item.accepts($0.account) }) { return true }
        problem = "扣款账户已停用或不属于本账本，请重新选择。"
        return false
    }

    private func setPlanPreferences(_ item:RecurringItem, accountID:String, automatic:Bool) {
        let prefs = UserDefaults.standard
        if !item.isTransfer { prefs.set(accountID,forKey:item.paymentAccountKey) }
        if automatic {
            if item.automaticFrom == nil { prefs.set(Date(),forKey:item.automaticStartKey) }
        } else {
            prefs.removeObject(forKey:item.automaticStartKey)
        }
    }

    func configurePlan(_ item:RecurringItem, accountID:String, automatic:Bool) {
        guard visiblePlans.contains(item), item.personal || !UserDefaults.standard.bool(forKey:"fc15_localOnly") else {
            problem = "计划或账本已变更，请重新打开"
            return
        }
        guard (!automatic && accountID == item.paymentAccountID) || availableForPlan(item,accountID) else { return }
        setPlanPreferences(item,accountID:accountID,automatic:automatic)
        dataRevision += 1
        if automatic { runScheduledBills() }
        else { PlanRefresh.schedule(recurringItems) }
    }

    #if !FAMILY_TESTFLIGHT
    func importStarterRecurringTemplates() {
        let now = Int64(Date().timeIntervalSince1970)
        let me = DatabaseManager.shared.currentMemberName
        let samples = [
            RecurringItem(id: "rec_tpl_housing", name: "房贷 / 房租", amountCents: 350_000, cycle: .monthly, billingDay: 10, categoryId: "housing", ownerName: me, isDeleted: false, updatedAt: now),
            RecurringItem(id: "rec_tpl_property", name: "小区物业 + 宽带", amountCents: 38_000, cycle: .monthly, billingDay: 5, categoryId: "utilities", ownerName: me, isDeleted: false, updatedAt: now),
            RecurringItem(id: "rec_tpl_icloud", name: "iCloud+ 家庭共享存储", amountCents: 2_100, cycle: .monthly, billingDay: 15, categoryId: "telecom", ownerName: me, isDeleted: false, updatedAt: now),
            RecurringItem(id: "rec_tpl_sams", name: "山姆会员年费", amountCents: 26_000, cycle: .yearly, billingDay: 1, categoryId: "groceries", ownerName: me, isDeleted: false, updatedAt: now)
        ]
        for s in samples {
            guard write({ try DatabaseManager.shared.saveRecurringItem(s) }) else { return }
        }
        triggerRemoteSync(reason: "导入固定支出模板")
        reload()
    }

    #endif

    @discardableResult
    func recordRecurringItemNow(_ item: RecurringItem, due: Date? = nil, account: Account? = nil,
                                separateFrom approved:[TransactionRecord] = [], priorMonth:Date? = nil) -> Bool {
        let date: Date
        if let priorMonth {
            guard due == nil, let day = item.due(in:priorMonth), day < Date(),
                  deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(day)) == true else {
                problem = "待核对期次已变更"
                return false
            }
            date = day
        } else { date = due ?? Date() }
        let accountID = due != nil || item.isTransfer ? item.paymentAccountID : (account?.id ?? "")
        guard recurringItems.contains(item), item.due(in: date) != nil,
              due != nil || scope.matches(family: !item.personal) else {
            problem = "计划已变更或本月无需入账"
            return false
        }
        if due == nil && !availableForPlan(item,accountID) { return false }
        do {
            let state = try DatabaseManager.shared.paymentStates([item],in:date)[item.id]
            if due != nil && state == .pending && deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(date)) == true {
                // Rebinding affects future installments. Old exceptions require explicit review.
                return false
            }
            let unavailable = item.isTransfer ? planPair(item) == nil :
                (!accountID.isEmpty && !accountSummaries.contains { $0.id == accountID && item.accepts($0.account) })
            if due != nil && (state == .similar || state == .outdated || (state == .pending && unavailable)) {
                deferPayment(item, date:date)
                return false
            } else if state?.booked == true || state == .removed {
                clearDeferred(item,month:date)
            }
            let separate = try state == .similar && due == nil && !approved.isEmpty &&
                DatabaseManager.shared.planCandidates(item,month:date) == approved
            guard state == .pending || separate else {
                if due == nil { problem = "本期已有相同记录或已移除，未重复记账。" }
                return false
            }
            let row = try DatabaseManager.shared.postPlan(item,date:date,accountID:accountID,approved:approved)
            clearDeferred(item,month:date)
            syncChanges([row])
            if due != nil {
                AutoNotifyPreference.postRecordedBanner(merchant:item.name,amountCents:item.amountCents,type:row.type)
            }
            return true
        } catch {
            if due != nil { deferPayment(item,date:date) }
            else { problem = error.localizedDescription }
            return false
        }
    }

    private func deferPayment(_ item:RecurringItem, date:Date) {
        let index = ScheduleMath.monthIndex(date)
        if deferredMonths[item.id]?.contains(index) != true {
            deferredMonths[item.id,default:[]].append(index)
        }
    }

    @Published private(set) var deferredMonths:[String:[Int]] =
        UserDefaults.standard.dictionary(forKey:"fc_plan_review_months") as? [String:[Int]] ?? [:] {
        didSet { UserDefaults.standard.set(deferredMonths,forKey:"fc_plan_review_months") }
    }
    func clearDeferred(_ item:RecurringItem, month:Date) {
        let index = ScheduleMath.monthIndex(month)
        guard let values = deferredMonths[item.id], values.contains(index) else { return }
        let kept = values.filter { $0 != index }
        deferredMonths[item.id] = kept.isEmpty ? nil : kept
    }

    func runScheduledBills(now: Date = Date()) {
        let prefs = UserDefaults.standard
        for item in recurringItems {
            guard item.amountCents > 0, item.amountCents < 1_000_000_000_000,
                  item.personal || !prefs.bool(forKey:"fc15_localOnly"),
                  let start = item.automaticFrom, start <= now else { continue }
            let dates = ScheduleMath.payableDates(since:start,through:now,first:item.firstMonth,
                count:item.installmentCount,day:item.billingDay,annualMonth:item.annualMonth)
            for due in dates {
                guard !Task.isCancelled else { return }
                recordRecurringItemNow(item,due:due)
            }
            if item.ended(on:now) {
                prefs.removeObject(forKey:item.automaticStartKey)
            } else {
                prefs.set(now,forKey:item.automaticStartKey)
            }
        }
        PlanRefresh.schedule(recurringItems)
    }

    func deleteRecurringItem(_ item: RecurringItem) {
        guard write({ try DatabaseManager.shared.softDeleteRecurringItem(id: item.id) }) else { return }
        deferredMonths[item.id] = nil
        item.forgetAutomation()
        if !item.personal { triggerRemoteSync(reason: "删除定期计划") }
        reload()
        PlanRefresh.schedule(recurringItems)
    }

    // MARK: - Family Savings Goals

    private func readPrivateGoals() throws -> [SavingsGoal] {
        guard let data = UserDefaults.standard.data(forKey:"fc15_local_goals") else { return [] }
        return try JSONDecoder().decode([SavingsGoal].self,from:data).filter { $0.isLocalGoal }
    }
    private func updatePrivateGoals(_ change:(inout [SavingsGoal]) throws -> Void) {
        _ = write {
            var rows = try readPrivateGoals()
            try change(&rows)
            UserDefaults.standard.set(try JSONEncoder().encode(rows),forKey:"fc15_local_goals")
            personalGoals = rows
        }
    }

    func addSavingsGoal(name: String, targetCents: Int, initialCents initial: Int, deadlineText: String,
                        personal: Bool = false, followsNetAssets: Bool = false) {
        guard targetCents > 0, initial >= 0 else { problem = "请检查金额"; return }
        let now = Int64(Date().timeIntervalSince1970)
        let goal = SavingsGoal(
            id: (personal ? "local_goal_" : "goal_") + UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            targetCents: targetCents,
            currentCents: initial,
            deadlineText: deadlineText.trimmingCharacters(in: .whitespacesAndNewlines),
            tracksNetAssets: followsNetAssets ? true : nil,
            trackingUpdatedAt: followsNetAssets ? now : nil,
            isDeleted: false,
            updatedAt: now
        )
        if personal { updatePrivateGoals { $0.insert(goal,at:0) }; return }
        var attributed = goal
        if initial > 0 {
            attributed.currentCents = 0
            guard write({ try attributed.addDeposit(initial, member: DatabaseManager.shared.currentMemberId, name: memberName) }) else { return }
        }
        guard write({ try DatabaseManager.shared.saveSavingsGoal(attributed) }) else { return }
        triggerRemoteSync(reason: "新增家庭目标")
        reload()
    }

    func setGoalTracking(_ goal:SavingsGoal, enabled:Bool) {
        if goal.isLocalGoal {
            updatePrivateGoals { rows in
                guard let i = rows.firstIndex(where:{ $0.id == goal.id }) else {
                    throw LedgerError("存钱目标已变更，请重新打开")
                }
                try rows[i].setTracking(enabled,now:Int64(Date().timeIntervalSince1970))
            }
            return
        }
        guard write({ try DatabaseManager.shared.setGoalTracking(id:goal.id,enabled:enabled) }) else { return }
        triggerRemoteSync(reason:"更新家庭存钱目标")
        reload()
    }

    func contributeToSavingsGoal(_ goal: SavingsGoal, amountYuan: Double) {
        guard let cents = cents(amountYuan) else { return }
        guard cents != 0 else { problem = "请检查金额"; return }
        if goal.isLocalGoal {
            updatePrivateGoals { rows in
                guard let i = rows.firstIndex(where:{ $0.id == goal.id }), cents > 0,
                      rows[i].currentCents <= Int.max - cents else { throw LedgerError("目标或金额无效") }
                guard !rows[i].followsNetAssets else { throw LedgerError("已存金额已跟随个人净资产，无需手动存入") }
                rows[i].currentCents += cents
            }
            return
        }
        guard write({ try DatabaseManager.shared.contributeToSavingsGoal(id: goal.id, deltaCents: cents) }) else { return }
        triggerRemoteSync(reason: "家庭目标存入")
        reload()
    }

    func deleteSavingsGoal(_ goal: SavingsGoal) {
        if goal.isLocalGoal { updatePrivateGoals { $0.removeAll { row in row.id == goal.id } }; return }
        guard write({ try DatabaseManager.shared.softDeleteSavingsGoal(id: goal.id) }) else { return }
        triggerRemoteSync(reason: "删除家庭目标")
        reload()
    }

    // MARK: - Official WeChat / Alipay CSV Reconciler

    func recheckPocket(_ original:TransactionRecord,payer:String,pocket:String,counter:String?,category:String) throws {
        guard scope != .personal, !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
              !UserDefaults.standard.bool(forKey:"fc_hide_amounts") else { throw LedgerError("请在家庭账本中显示金额后重试") }
        let saved = try DatabaseManager.shared.recheckPocket(original,payer:payer,pocket:pocket,counter:counter,category:category)
        if original.type != .expense { DatabaseManager.shared.notifyFamilyExpenses([saved]) }
        syncChanges([saved])
    }

    func recordPocket(_ edits:[PocketWrite], account:Account, additional:[Account] = [], sessionVisible:Bool = false) throws -> [TransactionRecord] {
        guard scope != .personal, !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
              (sessionVisible || !UserDefaults.standard.bool(forKey:"fc_hide_amounts")),
              sharedAccounts.contains(where:{ $0.account == account }) else {
            throw LedgerError("请在家庭账本中重新核对小荷包")
        }
        let saved = try DatabaseManager.shared.insertPocket(edits,account:account,additional:additional)
        DatabaseManager.shared.notifyFamilyExpenses(saved)
        NotificationCenter.default.post(name:.pocketInboxChanged,object:nil)
        syncChanges(saved)
        return saved
    }

    func importBillCSV(data: Data) async throws -> CSVImportReport {
        let report = try await Task.detached(priority: .userInitiated) { try BillCSVImporter.importAndReconcile(data: data) }.value
        if report.importedCount > 0 {
            triggerRemoteSync(reason: "官方账单查漏补录")
        }
        reload()
        return report
    }

    var editingNotice: EntryNotice.ID?
    @Published var entryNotice: EntryNotice?
    @Published var jumpToBill: String?
    func correctFamilyOrder(_ old:TransactionRecord, order:String, priorTransfer:String, payer:String,
                            purpose:String, category:String, account:Account?) throws {
        let db = DatabaseManager.shared
        guard scope != .personal, !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
              !UserDefaults.standard.bool(forKey:"fc_hide_amounts"), let name = try db.receiptMembers()[payer]
        else { throw LedgerError("请重新核对家庭账本和成员") }
        let row = try db.correctOrder(old,order:order,priorTransfer:priorTransfer,payer:payer,name:name,
                                      purpose:purpose,category:category,account:account)
        syncChanges([row])
    }

    func recordScreenshot(_ rows:[TransactionRecord], choices:[String:CaptureChoice], legacy:[String:String] = [:]) throws -> Int {
        let db = DatabaseManager.shared
        let me = db.currentMemberId
        let members = rows.contains(where:{ $0.paidByMemberId != me }) ? try db.receiptMembers() : [:]
        let localOnly = UserDefaults.standard.bool(forKey:"fc15_localOnly")
        guard !rows.isEmpty, rows.allSatisfy({ row in
            guard scope.matches(family:row.isFamilyBill), !localOnly || !row.isFamilyBill else { return false }
            return row.paidByMemberId == me || (row.isFamilyBill && row.type == .expense && members[row.paidByMemberId] == row.paidByName)
        }) else {
            throw LedgerError("账本已切换，请重新识别")
        }
        let result = try DatabaseManager.shared.insertReviewedCapture(rows,choices:choices,legacy:legacy)
        if !result.inserted.isEmpty || !result.updated.isEmpty { syncChanges(result.inserted + result.updated) }
        if !result.inserted.isEmpty { announceEntries(result.inserted.map(\.id)) }
        return result.inserted.count
    }

    func announceEntries(_ keys:[String]) {
        let rows = keys.compactMap { try? DatabaseManager.shared.transaction(id:$0) }.filter { !$0.isDeleted }
        guard !rows.isEmpty, rows.allSatisfy({ scope.matches(family:$0.isFamilyBill) }) else { return }
        undoToastMessage = nil
        undoIDs = []
        let notice = EntryNotice(rows:rows)
        entryNotice = notice
        Task {
            try? await Task.sleep(for:.seconds(8))
            while editingNotice == notice.id && entryNotice?.id == notice.id {
                do { try await Task.sleep(for:.milliseconds(300)) } catch { return }
            }
            if entryNotice?.id == notice.id { entryNotice = nil }
        }
    }
    func undoEntry(_ receipt:EntryNotice) {
        guard entryNotice?.id == receipt.id else { return }
        if applyBatch(receipt.rows,change:.delete) { entryNotice = nil }
    }

    func keepOriginal(_ original:TransactionRecord,copies:[TransactionRecord],source:String) {
        guard let saved = attempt({
            try DatabaseManager.shared.keepOriginal(original,copies:copies,source:source)
        }) else { return }
        if original.needsReview { DatabaseManager.shared.notifyFamilyExpenses(saved) }
        showUndoToast(message:"已保留原单，可恢复 \(copies.count) 条待核对记录",ids:copies.map(\.id))
        syncChanges(saved)
    }

    func completeOriginal(_ original:TransactionRecord, discarding copy:TransactionRecord, source:String) {
        guard let rows = attempt({
            try DatabaseManager.shared.completeOriginal(original,discarding:copy,source:source)
        }) else { return }
        DatabaseManager.shared.notifyFamilyExpenses(rows)
        showUndoToast(message:"原单已入账，可恢复另一笔待核对记录",ids:[copy.id])
        syncChanges(rows)
    }

    func deleteTransaction(_ tx: TransactionRecord, keeping original:TransactionRecord? = nil) {
        if let deleted = change({ try DatabaseManager.shared.softDeleteTransaction(id:tx.id,keeping:original,expected:original == nil ? nil : tx) }) {
            if deleted.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(deleted) }
                triggerRemoteSync(reason: "删除账单")
            }
            let masked = UserDefaults.standard.bool(forKey:"fc15_mask_names")
            showUndoToast(message:masked ? "已删除 1 笔账单" : "已删除「\(tx.merchant)」",ids:[tx.id])
            reload()
        }
    }

    func undoLastDelete() { restore(ids: undoIDs) }

    func restore(ids: [String]) {
        guard !ids.isEmpty, let rows = attempt({ try DatabaseManager.shared.restoreTransactions(ids: ids) }) else { return }
        if !Set(undoIDs).isDisjoint(with: ids) { undoIDs = []; undoToastMessage = nil }
        syncChanges(rows)
    }

    private func syncChanges(_ rows: [TransactionRecord]) {
        let shared = rows.filter { $0.isFamilyBill || $0.movedOutOfFamilyAt != nil }
        if !shared.isEmpty {
            Task { for row in shared { await CloudKitSyncManager.shared.enqueueTransactionUpload(row) } }
            triggerRemoteSync(reason: "账单变更")
        }
        reload()
    }

    func applyBatch(_ rows: [TransactionRecord], change: BatchChange, showUndo:Bool = true) -> Bool {
        guard let saved = attempt({ try DatabaseManager.shared.applyBatch(rows, change: change) }) else { return false }
        if showUndo, case .delete = change { showUndoToast(message: "已删除 \(saved.count) 笔", ids: saved.map(\.id)) }
        syncChanges(saved)
        return true
    }

    private func showUndoToast(message: String, ids: [String]) {
        entryNotice = nil
        undoToastMessage = message
        undoIDs = ids
        toastDismissTask?.cancel()
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled {
                undoToastMessage = nil
                undoIDs = []
            }
        }
    }

    func addAccount(name: String, scope: AccountScope, type: AccountType, initialYuan: Double, keywordsCSV: String) -> String? {
        guard let initial = cents(initialYuan) else { return nil }
        let keywords = keywordsCSV
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty }
        let jsonData = (try? JSONEncoder().encode(keywords)) ?? Data("[]".utf8)
        let now = Int64(Date().timeIntervalSince1970)
        let account = Account(
            id: "acc_\(UUID().uuidString.prefix(8))",
            ledgerId: scope == .shared ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            name: name,
            scope: scope,
            type: type,
            matchKeywordsJSON: String(data: jsonData, encoding: .utf8) ?? "[]",
            initialBalanceCents: initial,
            anchorAt: now,
            isDeleted: false,
            updatedAt: now
        )
        guard write({ try DatabaseManager.shared.saveAccount(account) }) else { return nil }
        if scope == .shared {
            triggerRemoteSync(reason: "新增共享账户")
        }
        reload()
        return account.id
    }

    @discardableResult
    func updateAccount(
        _ original: Account,
        name: String,
        scope: AccountScope,
        type: AccountType,
        initialYuan: Double,
        keywordsCSV: String
    ) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let initialCents = cents(initialYuan) else {
            problem = "请填写有效的账户名称与金额"
            return false
        }
        let keywords = keywordsCSV
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty }
        let jsonData = (try? JSONEncoder().encode(keywords)) ?? Data("[]".utf8)
        let now = Int64(Date().timeIntervalSince1970)
        var updated = original
        updated.name = trimmed
        updated.scope = scope
        updated.ledgerId = scope == .shared ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID
        updated.type = type
        updated.matchKeywordsJSON = String(data: jsonData, encoding: .utf8) ?? "[]"
        updated.initialBalanceCents = initialCents
        updated.updatedAt = max(now, original.updatedAt + 1)
        guard write({ try DatabaseManager.shared.saveAccount(updated) }) else { return false }
        if original.type == .credit && type != .credit { CardReminder.clear(original.id) }
        if scope == .shared || original.scope == .shared {
            triggerRemoteSync(reason: "更新账户设置")
        }
        reload()
        return true
    }

    @discardableResult
    func deleteAccount(_ account: Account) -> Bool {
        guard let deleted = attempt({ try DatabaseManager.shared.softDeleteAccount(id: account.id) }),
              deleted != nil else {
            return false
        }
        CardReminder.clear(account.id)
        if account.scope == .shared {
            triggerRemoteSync(reason: "删除共享账户")
        }
        reload()
        return true
    }

    func updateFamilyBudget(yuan: Double) {
        guard let amount = cents(yuan) else { return }
        guard write({ try DatabaseManager.shared.updateFamilyBudget(cents: amount) }) else { return }
        triggerRemoteSync(reason: "更新预算")
        reload()
    }

    #if !FAMILY_TESTFLIGHT
    func simulateScreenshotParse(sample: SamplePaymentScreen) {
        guard let parsed = ScreenshotPolicy.automaticBill(sample.ocrLines),
              let resolved = try? BillResolver.resolve(parsed,screenshot:true),
              let result = attempt({ try DatabaseManager.shared.insertTransaction(resolved.record) }) else {
            syncBannerText = "非支付截屏，已自动忽略"
            return
        }
        if !result.isDuplicate && result.record.ledgerId == DatabaseManager.familyLedgerID {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(result.record) }
            triggerRemoteSync(reason: "截屏入账")
        }
        syncBannerText = result.isDuplicate
            ? "重复账单已去重：\(result.record.merchant)"
            : "已入账：\(result.record.merchant) \(result.record.formattedAmount)（\(resolved.routingReason)）"
        reload()
    }
    #endif
}

#if !FAMILY_TESTFLIGHT
struct SamplePaymentScreen: Identifiable {
    let id = UUID()
    let title: String
    let ocrLines: [OCRLine]

    static let presets: [SamplePaymentScreen] = [
        SamplePaymentScreen(
            title: "微信支付 - 山姆会员商店 ¥328.50（亲属卡）",
            ocrLines: [
                OCRLine(text: "支付成功", box: CGRect(x: 0.35, y: 0.80, width: 0.30, height: 0.035)),
                OCRLine(text: "山姆会员商店", box: CGRect(x: 0.30, y: 0.72, width: 0.40, height: 0.030)),
                OCRLine(text: "¥328.50", box: CGRect(x: 0.25, y: 0.62, width: 0.50, height: 0.068)),
                OCRLine(text: "支付方式", box: CGRect(x: 0.08, y: 0.44, width: 0.22, height: 0.025)),
                OCRLine(text: "微信亲属卡", box: CGRect(x: 0.65, y: 0.44, width: 0.27, height: 0.025))
            ]
        ),
        SamplePaymentScreen(
            title: "支付宝 - 国家电网电费 ¥216.40（招行卡代付）",
            ocrLines: [
                OCRLine(text: "付款成功", box: CGRect(x: 0.35, y: 0.82, width: 0.30, height: 0.035)),
                OCRLine(text: "国家电网电费", box: CGRect(x: 0.30, y: 0.74, width: 0.40, height: 0.028)),
                OCRLine(text: "￥216.40", box: CGRect(x: 0.25, y: 0.64, width: 0.50, height: 0.065)),
                OCRLine(text: "付款方式", box: CGRect(x: 0.08, y: 0.46, width: 0.22, height: 0.025)),
                OCRLine(text: "招商银行信用卡(8821)", box: CGRect(x: 0.48, y: 0.46, width: 0.44, height: 0.025))
            ]
        ),
        SamplePaymentScreen(
            title: "微信支付 - 瑞幸咖啡 ¥19.90（个人零钱）",
            ocrLines: [
                OCRLine(text: "支付成功", box: CGRect(x: 0.35, y: 0.80, width: 0.30, height: 0.035)),
                OCRLine(text: "瑞幸咖啡", box: CGRect(x: 0.35, y: 0.72, width: 0.30, height: 0.028)),
                OCRLine(text: "¥19.90", box: CGRect(x: 0.30, y: 0.62, width: 0.40, height: 0.065)),
                OCRLine(text: "支付方式", box: CGRect(x: 0.08, y: 0.44, width: 0.22, height: 0.025)),
                OCRLine(text: "零钱", box: CGRect(x: 0.76, y: 0.44, width: 0.16, height: 0.025))
            ]
        )
    ]
}
#endif
