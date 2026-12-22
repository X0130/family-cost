import Combine
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
    @Published var scope: ViewScope = .family
    @Published var selectedMonth: Date = Date()
    @Published var transactions: [TransactionRecord] = []
    @Published var accountSummaries: [AccountBalanceSummary] = []
    @Published var merchantRules: [MerchantRule] = []
    @Published var familyBudgetCents: Int = 800_000
    @Published var syncBannerText: String?
    @Published var memberName: String = DatabaseManager.shared.currentMemberName
    @Published var peerStatusText: String = MultipeerSyncManager.shared.lastEventText
    @Published var connectedPeersCount: Int = 0

    private var cancellables: Set<AnyCancellable> = []

    init() {
        NotificationCenter.default.publisher(for: .familyCostDataDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reload()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .familyCostPeerStatusDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.peerStatusText = MultipeerSyncManager.shared.lastEventText
                self?.connectedPeersCount = MultipeerSyncManager.shared.connectedPeerNames.count
            }
            .store(in: &cancellables)
    }

    func updateMemberName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        DatabaseManager.shared.currentMemberName = trimmed
        memberName = trimmed
    }

    func triggerManualPeerSync() {
        if MultipeerSyncManager.shared.connectedPeerNames.isEmpty {
            MultipeerSyncManager.shared.restartDiscovery()
        } else {
            MultipeerSyncManager.shared.broadcastFamilySnapshot()
        }
    }

    var totalExpenseCents: Int {
        transactions.filter { $0.type == .expense }.reduce(0) { $0 + $1.amountCents }
    }

    var totalIncomeCents: Int {
        transactions.filter { $0.type == .income }.reduce(0) { $0 + $1.amountCents }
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

    func reload() {
        let db = DatabaseManager.shared
        transactions = (try? db.fetchTransactions(scope: scope, month: selectedMonth)) ?? []
        accountSummaries = (try? db.fetchAccountBalanceSummaries()) ?? []
        merchantRules = (try? db.fetchAllMerchantRules()) ?? []
        if let ledgers = try? db.fetchLedgers(),
           let family = ledgers.first(where: { $0.id == DatabaseManager.familyLedgerID }) {
            familyBudgetCents = family.monthlyBudgetCents
        }
    }

    func addManualTransaction(
        merchant: String,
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
        let record = TransactionRecord(
            id: UUID().uuidString,
            ledgerId: ledgerId,
            accountId: account?.id,
            targetAccountId: nil,
            type: type,
            amountCents: cents,
            categoryId: categoryId,
            merchant: merchant.isEmpty ? BillCategory.find(categoryId).name : merchant,
            note: "",
            occurredAt: now,
            paidByMemberId: db.currentMemberId,
            paidByName: db.currentMemberName,
            paymentLabel: account?.name ?? "手动记账",
            fingerprint: "\(now / 60)_\(cents)_\(BillResolver.normalizeMerchantKey(merchant))",
            isDeleted: false,
            updatedAt: now
        )
        if let result = try? db.insertTransaction(record), !result.isDuplicate {
            if result.record.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(result.record) }
                MultipeerSyncManager.shared.broadcastFamilySnapshot()
            }
        }
        reload()
    }

    func toggleLedger(for tx: TransactionRecord) {
        if let updated = try? DatabaseManager.shared.toggleTransactionLedger(id: tx.id) {
            Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
            MultipeerSyncManager.shared.broadcastFamilySnapshot()
            reload()
        }
    }

    func updateCategory(for tx: TransactionRecord, categoryId: String) {
        if let updated = try? DatabaseManager.shared.updateTransactionCategory(id: tx.id, categoryId: categoryId) {
            if updated.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(updated) }
                MultipeerSyncManager.shared.broadcastFamilySnapshot()
            }
            reload()
        }
    }

    func deleteTransaction(_ tx: TransactionRecord) {
        if let deleted = try? DatabaseManager.shared.softDeleteTransaction(id: tx.id) {
            if deleted.ledgerId == DatabaseManager.familyLedgerID {
                Task { await CloudKitSyncManager.shared.enqueueTransactionUpload(deleted) }
                MultipeerSyncManager.shared.broadcastFamilySnapshot()
            }
            reload()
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
            MultipeerSyncManager.shared.broadcastFamilySnapshot()
        }
        reload()
    }

    func updateFamilyBudget(yuan: Double) {
        try? DatabaseManager.shared.updateFamilyBudget(cents: Int((yuan * 100.0).rounded()))
        MultipeerSyncManager.shared.broadcastFamilySnapshot()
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
            MultipeerSyncManager.shared.broadcastFamilySnapshot()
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
