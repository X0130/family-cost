import Combine
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
    @Published var scope: ViewScope = .family
    @Published var selectedMonth: Date = Date()
    @Published var allMonthTransactions: [TransactionRecord] = []
    @Published var accountSummaries: [AccountBalanceSummary] = []
    @Published var merchantRules: [MerchantRule] = []
    @Published var recurringItems: [RecurringItem] = []
    @Published var savingsGoals: [SavingsGoal] = []
    @Published var eventTagSummaries: [EventTagSummary] = []
    @Published var pendingReviewTransactions: [TransactionRecord] = []
    @Published var lastMonthFamilyExpenseCents: Int = 0
    @Published var familyBudgetCents: Int = 800_000
    @Published var syncBannerText: String?
    @Published var memberName: String = DatabaseManager.shared.currentMemberName
    @Published var remoteConfig: RemoteSyncConfig = RemoteCloudSyncManager.shared.loadConfig()
    @Published var remoteStatusText: String = "未配置云同步（配置后支持双方 4G/5G 实时同步）"
    @Published var remoteConnected: Bool = false
    @Published var undoToastMessage: String?
    @Published var undoableTransactionId: String?

    private var cancellables: Set<AnyCancellable> = []
    private var pollingTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    init() {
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
                    self?.remoteStatusText = await RemoteCloudSyncManager.shared.lastStatusText
                    self?.remoteConnected = await RemoteCloudSyncManager.shared.isConnected
                }
            }
            .store(in: &cancellables)
    }

    func startForegroundAutoSync() {
        guard pollingTask == nil else { return }
        pollingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if RemoteCloudSyncManager.shared.loadConfig().isConfigured {
                    await RemoteCloudSyncManager.shared.syncNow(reason: "定时拉取")
                }
            }
        }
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
        await RemoteCloudSyncManager.shared.syncNow(reason: "下拉刷新")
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
        let expenses = list.filter { $0.type == .expense }.reduce(0) { $0 + $1.amountCents }
        let refunds = list.filter { $0.type == .refund }.reduce(0) { $0 + $1.amountCents }
        return max(0, expenses - refunds)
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
        recurringItems.reduce(0) { $0 + $1.monthlyEquivalentCents }
    }

    var upcomingRecurringItems: [RecurringItem] {
        recurringItems
            .filter { $0.daysUntilNextDue() <= 7 }
            .sorted { $0.daysUntilNextDue() < $1.daysUntilNextDue() }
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

        let famExpenses = transactions(for: .family).filter { $0.type == .expense }
        let grouped = Dictionary(grouping: famExpenses, by: \.categoryId)
            .map { (BillCategory.find($0.key).name, $0.value.reduce(0) { $0 + $1.amountCents }) }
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
        allMonthTransactions = (try? db.fetchTransactions(scope: .all, month: selectedMonth)) ?? []
        accountSummaries = (try? db.fetchAccountBalanceSummaries()) ?? []
        merchantRules = (try? db.fetchAllMerchantRules()) ?? []
        recurringItems = (try? db.fetchRecurringItems()) ?? []
        savingsGoals = (try? db.fetchSavingsGoals()) ?? []
        eventTagSummaries = (try? db.fetchEventTagSummaries()) ?? []
        pendingReviewTransactions = (try? db.fetchPendingReviewTransactions()) ?? []

        if let prevMonth = Calendar.current.date(byAdding: .month, value: -1, to: selectedMonth) {
            let prevTxs = (try? db.fetchTransactions(scope: .family, month: prevMonth)) ?? []
            let exp = prevTxs.filter { $0.type == .expense }.reduce(0) { $0 + $1.amountCents }
            let ref = prevTxs.filter { $0.type == .refund }.reduce(0) { $0 + $1.amountCents }
            lastMonthFamilyExpenseCents = max(0, exp - ref)
        }

        if let ledgers = try? db.fetchLedgers(),
           let family = ledgers.first(where: { $0.id == DatabaseManager.familyLedgerID }) {
            familyBudgetCents = family.monthlyBudgetCents
        }
    }

    func addManualTransaction(
        merchant: String,
        note: String = "",
        eventTag: String = "",
        amountYuan: Double,
        type: TransactionType,
        categoryId: String,
        ledgerId: String,
        account: Account?
    ) {
        let cents = Int((amountYuan * 100.0).rounded())
        guard cents > 0 else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let db = DatabaseManager.shared
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayMerchant = cleanMerchant.isEmpty ? BillCategory.find(categoryId).name : cleanMerchant
        let record = TransactionRecord(
            id: UUID().uuidString,
            ledgerId: ledgerId,
            accountId: account?.id,
            targetAccountId: nil,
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
            updatedAt: now
        )
        if let result = try? db.insertTransaction(record), !result.isDuplicate {
            if result.record.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(result.record) }
                triggerRemoteSync(reason: "手动记账")
            }
        }
        reload()
    }

    func toggleLedger(for tx: TransactionRecord) {
        if let updated = try? DatabaseManager.shared.toggleTransactionLedger(id: tx.id) {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
            triggerRemoteSync(reason: "切换账本")
            reload()
        }
    }

    func updateCategory(for tx: TransactionRecord, categoryId: String) {
        if let updated = try? DatabaseManager.shared.updateTransactionCategory(id: tx.id, categoryId: categoryId) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                triggerRemoteSync(reason: "修改分类")
            }
            reload()
        }
    }

    func updateTransactionDetails(for tx: TransactionRecord, merchant: String, note: String, eventTag: String? = nil) {
        if let updated = try? DatabaseManager.shared.updateTransactionDetails(id: tx.id, merchant: merchant, note: note, eventTag: eventTag) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                triggerRemoteSync(reason: "更新账单详情")
            }
            reload()
        }
    }

    func acknowledgeTransaction(_ tx: TransactionRecord, comment: String) {
        let me = DatabaseManager.shared.currentMemberName
        if let updated = try? DatabaseManager.shared.acknowledgeTransaction(id: tx.id, memberName: me, comment: comment) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                triggerRemoteSync(reason: "伴侣已阅互动")
            }
            reload()
        }
    }

    func confirmReview(for tx: TransactionRecord) {
        if let updated = try? DatabaseManager.shared.confirmTransactionReview(id: tx.id) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                triggerRemoteSync(reason: "确认待审账单")
            }
            reload()
        }
    }

    // MARK: - Recurring Fixed Costs / Subscriptions Radar

    func addRecurringItem(name: String, amountYuan: Double, cycle: RecurringCycle, billingDay: Int, categoryId: String) {
        let cents = Int((amountYuan * 100.0).rounded())
        guard cents > 0 else { return }
        let item = RecurringItem(
            id: "rec_\(UUID().uuidString.prefix(8))",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            amountCents: cents,
            cycle: cycle,
            billingDay: min(max(billingDay, 1), 31),
            categoryId: categoryId,
            ownerName: DatabaseManager.shared.currentMemberName,
            isDeleted: false,
            updatedAt: Int64(Date().timeIntervalSince1970)
        )
        try? DatabaseManager.shared.saveRecurringItem(item)
        triggerRemoteSync(reason: "新增固定支出")
        reload()
    }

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
            try? DatabaseManager.shared.saveRecurringItem(s)
        }
        triggerRemoteSync(reason: "导入固定支出模板")
        reload()
    }

    func recordRecurringItemNow(_ item: RecurringItem) {
        let sharedAcc = sharedAccounts.first?.account
        addManualTransaction(
            merchant: item.name,
            note: "固定支出雷达一键入账（\(item.cycle.displayName)）",
            amountYuan: Double(item.amountCents) / 100.0,
            type: .expense,
            categoryId: item.categoryId,
            ledgerId: DatabaseManager.familyLedgerID,
            account: sharedAcc
        )
    }

    func deleteRecurringItem(_ item: RecurringItem) {
        try? DatabaseManager.shared.softDeleteRecurringItem(id: item.id)
        triggerRemoteSync(reason: "删除固定支出")
        reload()
    }

    // MARK: - Family Savings Goals

    func addSavingsGoal(name: String, targetYuan: Double, initialYuan: Double, deadlineText: String) {
        let targetCents = Int((targetYuan * 100.0).rounded())
        guard targetCents > 0 else { return }
        let goal = SavingsGoal(
            id: "goal_\(UUID().uuidString.prefix(8))",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            targetCents: targetCents,
            currentCents: max(0, Int((initialYuan * 100.0).rounded())),
            deadlineText: deadlineText.trimmingCharacters(in: .whitespacesAndNewlines),
            isDeleted: false,
            updatedAt: Int64(Date().timeIntervalSince1970)
        )
        try? DatabaseManager.shared.saveSavingsGoal(goal)
        triggerRemoteSync(reason: "新增家庭目标")
        reload()
    }

    func contributeToSavingsGoal(_ goal: SavingsGoal, amountYuan: Double) {
        let cents = Int((amountYuan * 100.0).rounded())
        guard cents != 0 else { return }
        try? DatabaseManager.shared.contributeToSavingsGoal(id: goal.id, deltaCents: cents)
        triggerRemoteSync(reason: "家庭目标存入")
        reload()
    }

    func deleteSavingsGoal(_ goal: SavingsGoal) {
        try? DatabaseManager.shared.softDeleteSavingsGoal(id: goal.id)
        triggerRemoteSync(reason: "删除家庭目标")
        reload()
    }

    // MARK: - Official WeChat / Alipay CSV Reconciler

    func importBillCSV(data: Data) throws -> CSVImportReport {
        let report = try BillCSVImporter.importAndReconcile(data: data)
        if report.importedCount > 0 {
            triggerRemoteSync(reason: "官方账单查漏补录")
        }
        reload()
        return report
    }

    func deleteTransaction(_ tx: TransactionRecord) {
        if let deleted = try? DatabaseManager.shared.softDeleteTransaction(id: tx.id) {
            if deleted.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(deleted) }
                triggerRemoteSync(reason: "删除账单")
            }
            showUndoToast(message: "已删除「\(tx.merchant)」", transactionId: tx.id)
            reload()
        }
    }

    func undoLastDelete() {
        guard let id = undoableTransactionId else { return }
        if let restored = try? DatabaseManager.shared.restoreTransaction(id: id) {
            if restored.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(restored) }
                triggerRemoteSync(reason: "撤销删除")
            }
            undoToastMessage = nil
            undoableTransactionId = nil
            reload()
        }
    }

    private func showUndoToast(message: String, transactionId: String) {
        undoToastMessage = message
        undoableTransactionId = transactionId
        toastDismissTask?.cancel()
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled {
                undoToastMessage = nil
                undoableTransactionId = nil
            }
        }
    }

    func addAccount(name: String, scope: AccountScope, type: AccountType, initialYuan: Double, keywordsCSV: String) {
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
            initialBalanceCents: Int((initialYuan * 100.0).rounded()),
            anchorAt: now,
            isDeleted: false,
            updatedAt: now
        )
        try? DatabaseManager.shared.saveAccount(account)
        if scope == .shared {
            triggerRemoteSync(reason: "新增共享账户")
        }
        reload()
    }

    func updateFamilyBudget(yuan: Double) {
        try? DatabaseManager.shared.updateFamilyBudget(cents: Int((yuan * 100.0).rounded()))
        triggerRemoteSync(reason: "更新预算")
        reload()
    }

    func simulateScreenshotParse(sample: SamplePaymentScreen) {
        guard let parsed = PaymentLayoutParser.parse(sample.ocrLines),
              let resolved = try? BillResolver.resolve(parsed),
              let result = try? DatabaseManager.shared.insertTransaction(resolved.record) else {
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
}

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
