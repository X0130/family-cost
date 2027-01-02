import Foundation
import GRDB

enum LedgerKind: String, Codable, DatabaseValueConvertible {
    case personal
    case family
}

enum AccountScope: String, Codable, DatabaseValueConvertible {
    case shared
    case `private`
}

enum AccountType: String, Codable, DatabaseValueConvertible, CaseIterable {
    case debit
    case credit
    case wallet
    case sharedPot = "shared_pot"

    var displayName: String {
        switch self {
        case .debit: return "储蓄卡"
        case .credit: return "信用卡"
        case .wallet: return "电子钱包"
        case .sharedPot: return "家庭共同账户"
        }
    }
}

enum TransactionType: String, Codable, DatabaseValueConvertible, CaseIterable {
    case expense
    case income
    case transfer
    case refund

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .refund: return "退款"
        }
    }
}

enum RecurringCycle: String, Codable, DatabaseValueConvertible, CaseIterable {
    case monthly
    case yearly

    var displayName: String {
        switch self {
        case .monthly: return "每月"
        case .yearly: return "每年"
        }
    }
}

enum ViewScope: String, CaseIterable, Identifiable {
    case all = "全部"
    case family = "家庭"
    case personal = "我的"

    func includes(_ account: AccountScope) -> Bool {
        self == .all || (self == .family ? account == .shared : account == .private)
    }
    func matches(family: Bool) -> Bool {
        self == .all || (self == .family) == family
    }

    var id: String { rawValue }
}

struct Ledger: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "ledgers"

    var id: String
    var name: String
    var kind: LedgerKind
    var ckZoneName: String?
    var monthlyBudgetCents: Int
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, kind
        case ckZoneName = "ck_zone_name"
        case monthlyBudgetCents = "monthly_budget_cents"
        case updatedAt = "updated_at"
    }
}

struct Account: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "accounts"
    static let pocketName = "支付宝小荷包"
    static let pocketKeyword = "小荷包"

    var isAlipayPocket: Bool {
        (type == .wallet || type == .sharedPot) &&
            (name.contains(Self.pocketKeyword) || matchKeywords.contains(where:{ $0.contains(Self.pocketKeyword) }))
    }

    var typeLabel: String {
        isAlipayPocket && !name.contains(Self.pocketKeyword) ? Self.pocketName : type.displayName
    }

    func matchesSpokenAccount(_ word: String) -> Bool {
        if word == Self.pocketKeyword { return isAlipayPocket }
        if word == "支付宝" && isAlipayPocket { return false }
        return name.contains(word)
    }

    var id: String
    var ledgerId: String
    var name: String
    var scope: AccountScope
    var type: AccountType
    var matchKeywordsJSON: String
    var initialBalanceCents: Int
    var anchorAt: Int64
    var isDeleted: Bool
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case ledgerId = "ledger_id"
        case name, scope, type
        case matchKeywordsJSON = "match_keywords"
        case initialBalanceCents = "initial_balance_cents"
        case anchorAt = "anchor_at"
        case isDeleted = "is_deleted"
        case updatedAt = "updated_at"
    }

    var matchKeywords: [String] {
        get {
            guard let data = matchKeywordsJSON.data(using: .utf8),
                  let list = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let str = String(data: data, encoding: .utf8) {
                matchKeywordsJSON = str
            }
        }
    }
}

struct TransactionRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "transactions"

    var id: String
    var ledgerId: String
    var accountId: String?
    var targetAccountId: String?
    var type: TransactionType
    var amountCents: Int
    var categoryId: String
    var merchant: String
    var note: String
    var occurredAt: Int64
    var paidByMemberId: String
    var paidByName: String
    var paymentLabel: String
    var fingerprint: String
    var isDeleted: Bool
    var movedOutOfFamilyAt: Int64?
    var eventTag: String
    var partnerAckBy: String
    var partnerComment: String
    var needsReview: Bool
    var ackRevision: Int64 = 0
    var detailsRevision: Int64 = 0
    var categoryRevision: Int64 = 0
    var refundOf: String? = nil
    var feeCents: Int = 0
    var duplicateOf: String? = nil
    // A review decision is scoped to this pair. A third payment still needs its own check.
    var separateFrom: String? = nil
    // The existing wire/storage flag excludes unassigned bills from both
    // spending and balances on older clients, just like an incomplete transfer.
    var unresolvedTransfer: Bool = false
    var requiresAccount:Bool { unresolvedTransfer && type != .transfer }
    var isBankNotice:Bool {
        fingerprint.hasPrefix("sms-local:") || fingerprint.hasPrefix("sms-event:") || fingerprint.hasPrefix("order:sms_")
    }
    var sharedFingerprint:String { isBankNotice ? "sms-event:" + id : fingerprint }
    static let accountPreferencePrefix = "fc_auto_account."
    var accountPreference:String {
        let source = isBankNotice ? "bank" : fingerprint.hasPrefix("wallet:") ? "wallet" : "capture"
        return Self.accountPreference(ledger:ledgerId,source:source,type:type)
    }
    static func accountPreference(ledger:String,source:String,type:TransactionType) -> String {
        let kind = type == .refund ? "expense" : type.rawValue
        return accountPreferencePrefix + ledger + "." + source + "." + kind
    }
    // The person confirming a pocket entry need not be its payer.
    var pocketCheckerID: String? = nil
    var pocketCheckedBy: String? = nil
    var pocketCheckedAt: Int64? = nil
    var includedInReceipt:Bool { !isDeleted && duplicateOf == nil && !unresolvedTransfer }
    // Immutable notification direction, independent of editable merchant and notes.
    var pocketIncoming:Bool? = nil
    var pocketCheckerLabel: String? {
        guard let name = pocketCheckedBy, !name.isEmpty else { return nil }
        if pocketCheckerID == DatabaseManager.shared.currentMemberId { return "我" }
        return name == "我" ? "家人" : name
    }
    var netCost: Int {
        switch type {
        case .expense: return amountCents
        case .refund: return -amountCents
        case .transfer: return feeCents
        case .income: return 0
        }
    }
    var costCategory: String { type == .transfer ? "bank_fee" : categoryId }
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case ledgerId = "ledger_id"
        case accountId = "account_id"
        case targetAccountId = "target_account_id"
        case type
        case amountCents = "amount_cents"
        case categoryId = "category_id"
        case merchant, note
        case occurredAt = "occurred_at"
        case paidByMemberId = "paid_by_member_id"
        case paidByName = "paid_by_name"
        case paymentLabel = "payment_label"
        case fingerprint
        case isDeleted = "is_deleted"
        case categoryRevision = "category_revision"
        case detailsRevision = "details_revision"
        case ackRevision = "ack_revision"
        case refundOf = "refund_of"
        case feeCents = "fee_cents"
        case duplicateOf = "duplicate_of"
        case separateFrom = "separate_from"
        case unresolvedTransfer = "unresolved_transfer"
        case movedOutOfFamilyAt = "moved_out_of_family_at"
        case eventTag = "event_tag"
        case partnerAckBy = "partner_ack_by"
        case partnerComment = "partner_comment"
        case pocketCheckerID = "pocket_checker_id"
        case pocketCheckedBy = "pocket_checked_by"
        case pocketCheckedAt = "pocket_checked_at"
        case pocketIncoming = "pocket_incoming"
        case needsReview = "needs_review"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        ledgerId: String,
        accountId: String?,
        targetAccountId: String?,
        type: TransactionType,
        amountCents: Int,
        categoryId: String,
        merchant: String,
        note: String,
        occurredAt: Int64,
        paidByMemberId: String,
        paidByName: String,
        paymentLabel: String,
        fingerprint: String,
        isDeleted: Bool,
        movedOutOfFamilyAt: Int64? = nil,
        eventTag: String = "",
        partnerAckBy: String = "",
        partnerComment: String = "",
        needsReview: Bool = false,
        updatedAt: Int64
    ) {
        self.id = id
        self.ledgerId = ledgerId
        self.accountId = accountId
        self.targetAccountId = targetAccountId
        self.type = type
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.merchant = merchant
        self.note = note
        self.occurredAt = occurredAt
        self.paidByMemberId = paidByMemberId
        self.paidByName = paidByName
        self.paymentLabel = paymentLabel
        self.fingerprint = fingerprint
        self.isDeleted = isDeleted
        self.movedOutOfFamilyAt = movedOutOfFamilyAt
        self.eventTag = eventTag
        self.partnerAckBy = partnerAckBy
        self.partnerComment = partnerComment
        self.needsReview = needsReview
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ledgerId = try c.decode(String.self, forKey: .ledgerId)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        targetAccountId = try c.decodeIfPresent(String.self, forKey: .targetAccountId)
        type = try c.decode(TransactionType.self, forKey: .type)
        amountCents = try c.decode(Int.self, forKey: .amountCents)
        categoryId = try c.decode(String.self, forKey: .categoryId)
        merchant = try c.decode(String.self, forKey: .merchant)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        occurredAt = try c.decode(Int64.self, forKey: .occurredAt)
        paidByMemberId = try c.decode(String.self, forKey: .paidByMemberId)
        paidByName = try c.decode(String.self, forKey: .paidByName)
        paymentLabel = try c.decode(String.self, forKey: .paymentLabel)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        categoryRevision = try c.decodeIfPresent(Int64.self, forKey: .categoryRevision) ?? 0
        detailsRevision = try c.decodeIfPresent(Int64.self, forKey: .detailsRevision) ?? 0
        ackRevision = try c.decodeIfPresent(Int64.self, forKey: .ackRevision) ?? 0
        refundOf = try c.decodeIfPresent(String.self, forKey: .refundOf)
        feeCents = try c.decodeIfPresent(Int.self, forKey: .feeCents) ?? 0
        duplicateOf = try c.decodeIfPresent(String.self, forKey: .duplicateOf)
        separateFrom = try c.decodeIfPresent(String.self, forKey: .separateFrom)
        let explicitPending = try c.decodeIfPresent(Bool.self, forKey: .unresolvedTransfer)
        unresolvedTransfer = explicitPending ?? false
        movedOutOfFamilyAt = try c.decodeIfPresent(Int64.self, forKey: .movedOutOfFamilyAt)
        eventTag = try c.decodeIfPresent(String.self, forKey: .eventTag) ?? ""
        partnerAckBy = try c.decodeIfPresent(String.self, forKey: .partnerAckBy) ?? ""
        partnerComment = try c.decodeIfPresent(String.self, forKey: .partnerComment) ?? ""
        needsReview = try c.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
        pocketCheckerID = try c.decodeIfPresent(String.self,forKey:.pocketCheckerID)
        pocketCheckedBy = try c.decodeIfPresent(String.self,forKey:.pocketCheckedBy)
        pocketCheckedAt = try c.decodeIfPresent(Int64.self,forKey:.pocketCheckedAt)
        pocketIncoming = try c.decodeIfPresent(Bool.self,forKey:.pocketIncoming)
        
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        if explicitPending == nil && type == .transfer && (accountId == nil || targetAccountId == nil) { unresolvedTransfer = true }
        if unresolvedTransfer || duplicateOf != nil { needsReview = true }
    }

    var occurredDate: Date {
        Date(timeIntervalSince1970: TimeInterval(occurredAt))
    }

    var formattedAmount: String {
        MoneyFormat.yuan(fromCents: amountCents)
    }
}

struct RecurringItem: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "recurring_items"

    var id: String
    var name: String
    var amountCents: Int
    var cycle: RecurringCycle
    var billingDay: Int // 1...31
    var categoryId: String
    var ownerName: String
    var isDeleted: Bool
    var updatedAt: Int64
    var firstMonth: Int? = nil
    var installmentCount: Int? = nil
    var transferFromID: String? = nil
    var transferToID: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, cycle
        case amountCents = "amount_cents"
        case billingDay = "billing_day"
        case categoryId = "category_id"
        case ownerName = "owner_name"
        case isDeleted = "is_deleted"
        case updatedAt = "updated_at"
        case firstMonth = "first_month"
        case installmentCount = "installment_count"
        case transferFromID = "transfer_from_id"
        case transferToID = "transfer_to_id"
    }

    private static let transferTag = "fc.transfer.v1."
    var isTransfer:Bool {
        categoryId == "transfer" || categoryId.hasPrefix(Self.transferTag) ||
            transferFromID != nil || transferToID != nil
    }
    var hasTransferPair:Bool {
        guard let from = transferFromID, let to = transferToID else { return false }
        return !from.isEmpty && !to.isEmpty && from != to
    }

    // Old clients treat every visible recurring item as an expense. Keep transfers
    // hidden on those devices. A removed transfer has no endpoints or value.
    func forFamilySync(shared:Set<String>) -> RecurringItem? {
        guard !personal else { return nil }
        guard isTransfer else { return self }
        var wire = self
        wire.isDeleted = true
        wire.categoryId = "transfer"
        if isDeleted {
            wire.amountCents = 0
            wire.transferFromID = nil
            wire.transferToID = nil
        } else {
            guard hasTransferPair, let from = transferFromID, let to = transferToID,
                  shared.contains(from), shared.contains(to) else { return nil }
            // Older clients keep category_id but strip new keys on a same-timestamp echo.
            // Carry the direction in that field on the wire only, never in the catalog.
            wire.categoryId = Self.transferTag + Data(from.utf8).base64EncodedString()
                + "." + Data(to.utf8).base64EncodedString()
        }
        return wire
    }

    var fromFamilySync:RecurringItem? {
        guard !personal else { return nil }
        var item = restoredSchedule
        if categoryId.hasPrefix(Self.transferTag) {
            let parts = categoryId.dropFirst(Self.transferTag.count).split(separator:".",omittingEmptySubsequences:false)
            guard isDeleted, amountCents > 0, parts.count == 2,
                  let source = Data(base64Encoded:String(parts[0])),
                  let target = Data(base64Encoded:String(parts[1])),
                  let from = String(data:source,encoding:.utf8), let to = String(data:target,encoding:.utf8),
                  transferFromID == nil || transferFromID == from,
                  transferToID == nil || transferToID == to else { return nil }
            item.categoryId = "transfer"
            item.transferFromID = from
            item.transferToID = to
        }
        if item.isTransfer {
            if isDeleted && amountCents == 0 { return item }
            guard item.hasTransferPair, amountCents > 0 else { return nil }
            item.isDeleted = false
        }
        return item
    }

    // Only the automation switch and the optional expense binding are device-local.
    var automaticStartKey: String { "fc_recurring_start_" + id }
    var paymentAccountKey: String { "fc_plan_account_" + id }
    var paymentAccountID: String {
        if isTransfer { return transferFromID ?? "" }
        return UserDefaults.standard.string(forKey:paymentAccountKey) ?? ""
    }
    var automaticFrom: Date? { UserDefaults.standard.object(forKey:automaticStartKey) as? Date }
    func accepts(_ account:Account) -> Bool {
        !account.isDeleted && account.ledgerId == ledgerID && account.scope == (personal ? .private : .shared) &&
            !WalletPrefs.archived.contains(account.id)
    }
    func forgetAutomation() {
        UserDefaults.standard.removeObject(forKey:automaticStartKey)
        UserDefaults.standard.removeObject(forKey:paymentAccountKey)
    }

    var personal: Bool { id.hasPrefix("localplan_") }
    var ledgerID: String { personal ? DatabaseManager.personalLedgerID : DatabaseManager.familyLedgerID }

    var restoredSchedule: RecurringItem {
        guard let window = ScheduleMath.scheduleFromID(id) else { return self }
        var result = self
        result.firstMonth = window.first
        result.installmentCount = window.count
        return result
    }

    func period(in date: Date) -> Int? {
        ScheduleMath.period(in: ScheduleMath.monthIndex(date), first: firstMonth, count: installmentCount)
    }

    func due(in date: Date) -> Date? {
        guard period(in: date) != nil else { return nil }
        return ScheduleMath.due(in: date, day: billingDay, annualMonth: annualMonth)
    }

    func ended(on date: Date) -> Bool {
        guard let firstMonth, let installmentCount else { return false }
        return ScheduleMath.monthIndex(date) >= firstMonth && period(in: date) == nil
    }

    var monthlyEquivalentCents: Int {
        cycle == .monthly ? amountCents : Int((Double(amountCents) / 12.0).rounded())
    }

    // Keep the wire format compatible. Annual entries carry their month in the stable ID.
    var annualMonth: Int? {
        guard cycle == .yearly else { return nil }
        if let tail = id.components(separatedBy: "_m").last, id.contains("_m"),
           let month = Int(tail), (1...12).contains(month) { return month }
        return Calendar.current.component(.month, from: Date(timeIntervalSince1970: Double(updatedAt)))
    }

    func daysUntilNextDue(from now: Date = Date()) -> Int {
        ScheduleMath.next(from: now, day: billingDay, annualMonth: annualMonth)
    }

    func paymentID(_ date: Date) -> String {
        let c = Calendar.current
        return "scheduled_\(id)_\(c.component(.year, from: date))_\(c.component(.month, from: date))"
    }

}

struct SavingsGoal: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "savings_goals"

    var id: String
    var name: String
    var targetCents: Int
    var currentCents: Int
    var deadlineText: String
    var depositsJSON: String? = nil
    // Nil is a legacy manual goal. Only the choice is synced, never a computed balance.
    var tracksNetAssets: Bool? = nil
    var trackingUpdatedAt: Int64? = nil
    var isDeleted: Bool
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name
        case targetCents = "target_cents"
        case currentCents = "current_cents"
        case deadlineText = "deadline_text"
        case depositsJSON = "deposits_json"
        case tracksNetAssets = "tracks_net_assets"
        case trackingUpdatedAt = "tracking_updated_at"
        case isDeleted = "is_deleted"
        case updatedAt = "updated_at"
    }

    var followsNetAssets: Bool {
        tracksNetAssets == true && !isPosition && !id.hasPrefix("wish_")
    }

    struct Progress {
        let saved: Int
        let remaining: Int
        let fraction: Double
    }

    func progress(netAssets: Int) -> Progress {
        let saved = followsNetAssets ? netAssets : currentCents
        let gap = targetCents.subtractingReportingOverflow(saved)
        let fraction = targetCents > 0 ? Double(saved) / Double(targetCents) : 0
        return Progress(saved:saved, remaining:gap.overflow ? Int.max : max(0,gap.partialValue),
                        fraction:min(1,max(0,fraction)))
    }

    mutating func setTracking(_ enabled: Bool, now:Int64) throws {
        guard !isDeleted, !isPosition, !id.hasPrefix("wish_"), updatedAt < Int64.max else {
            throw LedgerError("存钱目标已变更，请重新打开")
        }
        guard followsNetAssets != enabled else { return }
        tracksNetAssets = enabled
        updatedAt = max(now,updatedAt + 1)
        trackingUpdatedAt = updatedAt
    }
}

struct EventTagSummary: Identifiable, Hashable {
    var id: String { tag }
    let tag: String
    let totalExpenseCents: Int
    let count: Int
}

struct FamilyHealthInsight {
    let thisMonthExpenseCents: Int
    let lastMonthExpenseCents: Int
    let fixedMonthlyCents: Int
    let dailyRemainingCents: Int
    let topCategoryName: String
    let topCategoryCents: Int
    let summaryHeadline: String
}

struct MerchantRule: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "merchant_rules"

    var id: String { merchantKey }
    var merchantKey: String
    var categoryId: String
    var defaultLedgerId: String
    var hitCount: Int
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case merchantKey = "merchant_key"
        case categoryId = "category_id"
        case defaultLedgerId = "default_ledger_id"
        case hitCount = "hit_count"
        case updatedAt = "updated_at"
    }
}

struct AccountBalanceSummary: Identifiable, Hashable {
    var id: String { account.id }
    let account: Account
    let currentBalanceCents: Int
}

struct BillCategory: Identifiable, Hashable {
    let id: String
    let name: String
    let symbol: String
    let type: TransactionType

    var parentID: String? = nil

    static let original: [BillCategory] = [
        BillCategory(id: "dining", name: "餐饮", symbol: "fork.knife", type: .expense),
        BillCategory(id: "groceries", name: "买菜日用", symbol: "basket", type: .expense),
        BillCategory(id: "utilities", name: "水电物业", symbol: "bolt.fill", type: .expense),
        BillCategory(id: "transport", name: "交通出行", symbol: "car.fill", type: .expense),
        BillCategory(id: "shopping", name: "购物服饰", symbol: "bag.fill", type: .expense),
        BillCategory(id: "housing", name: "房贷房租", symbol: "house.fill", type: .expense),
        BillCategory(id: "medical", name: "医疗健康", symbol: "cross.case.fill", type: .expense),
        BillCategory(id: "entertainment", name: "休闲娱乐", symbol: "film.fill", type: .expense),
        BillCategory(id: "telecom", name: "通讯订阅", symbol: "wifi", type: .expense),
        BillCategory(id: "other_expense", name: "其他支出", symbol: "ellipsis.circle", type: .expense),
        BillCategory(id: "salary", name: "工资收入", symbol: "banknote.fill", type: .income),
        BillCategory(id: "bonus", name: "奖金理财", symbol: "chart.line.uptrend.xyaxis", type: .income),
        BillCategory(id: "bank_fee", name: "手续费", symbol: "creditcard", type: .expense),
        BillCategory(id: "other_income", name: "其他收入", symbol: "plus.circle", type: .income),
        BillCategory(id: "transfer", name: "账户互转", symbol: "arrow.left.arrow.right", type: .transfer),
        BillCategory(id: "refund", name: "退款冲销", symbol: "arrow.uturn.backward.circle", type: .refund)
    ]

    static let presetEventTags: [String] = [
        "房子装修", "国庆旅游", "宝宝成长", "过年开销", "爱车养护", "宠物专项"
    ]

    static func find(_ id: String) -> BillCategory {
        builtins[id] ?? CategoryCatalog.decode(id) ?? original[9]
    }
}

struct FamilySyncPacket: Codable {
    let senderMemberId: String
    let senderName: String
    let sharedAccounts: [Account]
    let familyTransactions: [TransactionRecord]
    let familyBudgetCents: Int
    var familyBudgetUpdatedAt: Int64? = nil
    var recurringItems: [RecurringItem]? = nil
    var savingsGoals: [SavingsGoal]? = nil
    var sharedShortcutURL: String? = nil
}

struct FullBackupArchive: Codable {
    let version: Int
    let exportedAt: Int64
    let memberName: String
    let ledgers: [Ledger]
    let accounts: [Account]
    let transactions: [TransactionRecord]
    let merchantRules: [MerchantRule]
    var recurringItems: [RecurringItem]? = nil
    var personalPlans: [RecurringItem]? = nil
    var savingsGoals: [SavingsGoal]? = nil
    var customCategoryIDs: [String]? = nil
    let remoteProvider: String
    let remoteEndpointURL: String
    let remoteApiKey: String
    let remoteFamilyCode: String
}


struct GoalDeposit: Codable, Hashable, Identifiable {
    let id: String
    let member: String
    let name: String
    let cents: Int
    var recordedAt: Double? = nil
}

extension SavingsGoal {
    var isLocalGoal: Bool { id.hasPrefix("local_goal_") }
    var deposits: [GoalDeposit] {
        guard let depositsJSON else { return [] }
        return (try? JSONDecoder().decode([GoalDeposit].self, from: Data(depositsJSON.utf8))) ?? []
    }

    private mutating func storeDeposits(_ entries: [GoalDeposit]) throws {
        depositsJSON = String(decoding: try JSONEncoder().encode(entries.sorted { $0.id < $1.id }), as: UTF8.self)
    }

    mutating func addDeposit(_ cents: Int, member: String, name: String) throws {
        try storeDeposits(deposits + [GoalDeposit(id: UUID().uuidString, member: member, name: name, cents: cents, recordedAt: Date().timeIntervalSince1970)])
        currentCents += cents
    }

    func merging(_ other: SavingsGoal) throws -> SavingsGoal {
        var latest = updatedAt >= other.updatedAt ? self : other
        guard !latest.isDeleted, !latest.isPosition else { return latest }
        // An offline deposit advances the goal revision, not the tracking preference.
        // For simultaneous settings, prefer manual mode on both devices.
        let preference = [self,other].filter { $0.tracksNetAssets != nil }.max {
            ($0.trackingUpdatedAt ?? 0, $0.followsNetAssets ? 0 : 1) <
            ($1.trackingUpdatedAt ?? 0, $1.followsNetAssets ? 0 : 1)
        }
        if let preference, latest.trackingUpdatedAt != preference.trackingUpdatedAt ||
            latest.tracksNetAssets != preference.tracksNetAssets {
            latest.tracksNetAssets = preference.tracksNetAssets
            latest.trackingUpdatedAt = preference.trackingUpdatedAt
            if latest.updatedAt < Int64.max { latest.updatedAt += 1 }
        }
        let entries = Dictionary((deposits + other.deposits).map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
        guard !entries.isEmpty else { return latest }
        if entries.count > latest.deposits.count {
            let baseline = min(max(0, currentCents - deposits.reduce(0) { $0 + $1.cents }),
                               max(0, other.currentCents - other.deposits.reduce(0) { $0 + $1.cents }))
            latest.currentCents = max(latest.currentCents, baseline + entries.values.reduce(0) { $0 + $1.cents })
            try latest.storeDeposits(Array(entries.values))
            if latest.updatedAt < Int64.max { latest.updatedAt += 1 }
        }
        return latest
    }
}
