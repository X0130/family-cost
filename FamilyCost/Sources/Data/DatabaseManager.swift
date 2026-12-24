import Foundation
import GRDB

final class DatabaseManager {
    static let shared = DatabaseManager()
    static let appGroupID = "group.com.familycost.shared"
    static let familyLedgerID = "ledger_family_default"
    static let personalLedgerID = "ledger_personal_default"

    let dbPool: DatabasePool

    var currentMemberId: String {
        let defaults = UserDefaults(suiteName: Self.appGroupID) ?? .standard
        if let existing = defaults.string(forKey: "member_id") {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: "member_id")
        return generated
    }

    var currentMemberName: String {
        get {
            let defaults = UserDefaults(suiteName: Self.appGroupID) ?? .standard
            return defaults.string(forKey: "member_name") ?? "我"
        }
        set {
            let defaults = UserDefaults(suiteName: Self.appGroupID) ?? .standard
            defaults.set(newValue, forKey: "member_name")
        }
    }

    private init() {
        let url = Self.resolveDatabaseURL()
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let backupURL = url.deletingLastPathComponent().appendingPathComponent("familycost.pre-migration.sqlite")
                try? FileManager.default.removeItem(at: backupURL)
                try? FileManager.default.copyItem(at: url, to: backupURL)
            }
            dbPool = try DatabasePool(path: url.path, configuration: config)
            try migrator.migrate(dbPool)
            try seedIfNeeded()
        } catch {
            fatalError("Failed to initialize SQLite database: \(error)")
        }
    }

    private static func resolveDatabaseURL() -> URL {
        let baseDir: URL
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            baseDir = container
        } else {
            baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        }
        let dir = baseDir.appendingPathComponent("FamilyCost", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("familycost.sqlite")
    }

    private var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial_schema") { db in
            try db.create(table: "ledgers") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("ck_zone_name", .text)
                t.column("monthly_budget_cents", .integer).notNull().defaults(to: 800_000)
                t.column("updated_at", .integer).notNull()
            }

            try db.create(table: "accounts") { t in
                t.column("id", .text).primaryKey()
                t.column("ledger_id", .text).notNull().references("ledgers", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("scope", .text).notNull()
                t.column("type", .text).notNull()
                t.column("match_keywords", .text).notNull().defaults(to: "[]")
                t.column("initial_balance_cents", .integer).notNull().defaults(to: 0)
                t.column("anchor_at", .integer).notNull()
                t.column("is_deleted", .boolean).notNull().defaults(to: false)
                t.column("updated_at", .integer).notNull()
            }

            try db.create(table: "transactions") { t in
                t.column("id", .text).primaryKey()
                t.column("ledger_id", .text).notNull().references("ledgers", onDelete: .cascade)
                t.column("account_id", .text)
                t.column("target_account_id", .text)
                t.column("type", .text).notNull()
                t.column("amount_cents", .integer).notNull()
                t.column("category_id", .text).notNull()
                t.column("merchant", .text).notNull()
                t.column("note", .text).notNull().defaults(to: "")
                t.column("occurred_at", .integer).notNull()
                t.column("paid_by_member_id", .text).notNull()
                t.column("paid_by_name", .text).notNull()
                t.column("payment_label", .text).notNull()
                t.column("fingerprint", .text).notNull()
                t.column("is_deleted", .boolean).notNull().defaults(to: false)
                t.column("updated_at", .integer).notNull()
            }

            try db.create(index: "idx_tx_ledger_time", on: "transactions", columns: ["ledger_id", "occurred_at"])
            try db.create(index: "idx_tx_fingerprint", on: "transactions", columns: ["fingerprint"])

            try db.create(table: "merchant_rules") { t in
                t.column("merchant_key", .text).primaryKey()
                t.column("category_id", .text).notNull()
                t.column("default_ledger_id", .text).notNull()
                t.column("hit_count", .integer).notNull().defaults(to: 1)
                t.column("updated_at", .integer).notNull()
            }
        }

        migrator.registerMigration("v2_family_tombstone") { db in
            try db.alter(table: "transactions") { t in
                t.add(column: "moved_out_of_family_at", .integer)
            }
        }

        migrator.registerMigration("v3_family_features") { db in
            try db.alter(table: "transactions") { t in
                t.add(column: "event_tag", .text).notNull().defaults(to: "")
                t.add(column: "partner_ack_by", .text).notNull().defaults(to: "")
                t.add(column: "partner_comment", .text).notNull().defaults(to: "")
                t.add(column: "needs_review", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "recurring_items") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("amount_cents", .integer).notNull()
                t.column("cycle", .text).notNull()
                t.column("billing_day", .integer).notNull().defaults(to: 1)
                t.column("category_id", .text).notNull()
                t.column("owner_name", .text).notNull()
                t.column("is_deleted", .boolean).notNull().defaults(to: false)
                t.column("updated_at", .integer).notNull()
            }

            try db.create(table: "savings_goals") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("target_cents", .integer).notNull()
                t.column("current_cents", .integer).notNull().defaults(to: 0)
                t.column("deadline_text", .text).notNull().defaults(to: "")
                t.column("is_deleted", .boolean).notNull().defaults(to: false)
                t.column("updated_at", .integer).notNull()
            }
        }
        return migrator
    }

    private func seedIfNeeded() throws {
        // Use epoch 1 for starter seeds so any real user edit or NAS cloud record always wins during sync/reinstall.
        let seedEpoch: Int64 = 1
        try dbPool.write { db in
            let ledgerCount = try Ledger.fetchCount(db)
            guard ledgerCount == 0 else { return }

            let family = Ledger(
                id: Self.familyLedgerID,
                name: "家庭共同账本",
                kind: .family,
                ckZoneName: CloudKitSyncManager.familyZoneName,
                monthlyBudgetCents: 800_000,
                updatedAt: seedEpoch
            )
            let personal = Ledger(
                id: Self.personalLedgerID,
                name: "我的个人账本",
                kind: .personal,
                ckZoneName: nil,
                monthlyBudgetCents: 300_000,
                updatedAt: seedEpoch
            )
            try family.insert(db)
            try personal.insert(db)

            let starterAccounts: [Account] = [
                Account(
                    id: "acc_shared_pot",
                    ledgerId: Self.familyLedgerID,
                    name: "支付宝小荷包",
                    scope: .shared,
                    type: .sharedPot,
                    matchKeywordsJSON: #"["小荷包","家庭基金"]"#,
                    initialBalanceCents: 1_500_000,
                    anchorAt: seedEpoch,
                    isDeleted: false,
                    updatedAt: seedEpoch
                ),
                Account(
                    id: "acc_shared_debit",
                    ledgerId: Self.familyLedgerID,
                    name: "家庭储蓄卡(6019)",
                    scope: .shared,
                    type: .debit,
                    matchKeywordsJSON: #"["6019","家庭卡"]"#,
                    initialBalanceCents: 4_200_000,
                    anchorAt: seedEpoch,
                    isDeleted: false,
                    updatedAt: seedEpoch
                ),
                Account(
                    id: "acc_shared_kin",
                    ledgerId: Self.familyLedgerID,
                    name: "微信亲属卡",
                    scope: .shared,
                    type: .sharedPot,
                    matchKeywordsJSON: #"["亲属卡","亲情卡"]"#,
                    initialBalanceCents: 300_000,
                    anchorAt: seedEpoch,
                    isDeleted: false,
                    updatedAt: seedEpoch
                ),
                Account(
                    id: "acc_private_cmb",
                    ledgerId: Self.personalLedgerID,
                    name: "招行信用卡(8821)",
                    scope: .private,
                    type: .credit,
                    matchKeywordsJSON: #"["8821","招商银行","招行"]"#,
                    initialBalanceCents: 0,
                    anchorAt: seedEpoch,
                    isDeleted: false,
                    updatedAt: seedEpoch
                ),
                Account(
                    id: "acc_private_wechat",
                    ledgerId: Self.personalLedgerID,
                    name: "微信零钱",
                    scope: .private,
                    type: .wallet,
                    matchKeywordsJSON: #"["零钱","零钱通"]"#,
                    initialBalanceCents: 245_000,
                    anchorAt: seedEpoch,
                    isDeleted: false,
                    updatedAt: seedEpoch
                )
            ]
            for account in starterAccounts {
                try account.insert(db)
            }
        }
    }

    // MARK: - Queries

    func fetchLedgers() throws -> [Ledger] {
        try dbPool.read { db in
            try Ledger.fetchAll(db)
        }
    }

    func fetchActiveAccounts() throws -> [Account] {
        try dbPool.read { db in
            try Account
                .filter(Column("is_deleted") == false)
                .order(Column("scope").desc, Column("name").asc)
                .fetchAll(db)
        }
    }

    func fetchTransactions(scope: ViewScope, month: Date) throws -> [TransactionRecord] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let start = Int64(interval.start.timeIntervalSince1970)
        let end = Int64(interval.end.timeIntervalSince1970)

        return try dbPool.read { db in
            var request = TransactionRecord
                .filter(Column("is_deleted") == false)
                .filter(Column("occurred_at") >= start && Column("occurred_at") < end)
                .order(Column("occurred_at").desc)

            switch scope {
            case .family:
                request = request.filter(Column("ledger_id") == Self.familyLedgerID)
            case .personal:
                request = request.filter(Column("ledger_id") == Self.personalLedgerID)
            case .all:
                break
            }
            return try request.fetchAll(db)
        }
    }

    /// Event-sourced derived balance: initial_balance + inflows - outflows.
    /// Guarantees concurrent edits from two phones never overwrite each other's balance.
    func fetchAccountBalanceSummaries() throws -> [AccountBalanceSummary] {
        try dbPool.read { db in
            let accounts = try Account
                .filter(Column("is_deleted") == false)
                .order(Column("scope").desc, Column("name").asc)
                .fetchAll(db)

            let transactions = try TransactionRecord
                .filter(Column("is_deleted") == false)
                .fetchAll(db)

            var deltas: [String: Int] = [:]
            for tx in transactions {
                if let src = tx.accountId {
                    switch tx.type {
                    case .expense, .transfer:
                        deltas[src, default: 0] -= tx.amountCents
                    case .income, .refund:
                        deltas[src, default: 0] += tx.amountCents
                    }
                }
                if tx.type == .transfer, let dst = tx.targetAccountId {
                    deltas[dst, default: 0] += tx.amountCents
                }
            }

            return accounts.map { acc in
                let balance = acc.initialBalanceCents + (deltas[acc.id] ?? 0)
                return AccountBalanceSummary(account: acc, currentBalanceCents: balance)
            }
        }
    }

    func fetchMerchantRule(for merchantKey: String) throws -> MerchantRule? {
        try dbPool.read { db in
            try MerchantRule.fetchOne(db, key: merchantKey)
        }
    }

    func fetchAllMerchantRules() throws -> [MerchantRule] {
        try dbPool.read { db in
            try MerchantRule.order(Column("hit_count").desc).fetchAll(db)
        }
    }

    func fetchRecurringItems() throws -> [RecurringItem] {
        try dbPool.read { db in
            try RecurringItem
                .filter(Column("is_deleted") == false)
                .order(Column("billing_day").asc)
                .fetchAll(db)
        }
    }

    func fetchSavingsGoals() throws -> [SavingsGoal] {
        try dbPool.read { db in
            try SavingsGoal
                .filter(Column("is_deleted") == false)
                .order(Column("updated_at").desc)
                .fetchAll(db)
        }
    }

    func fetchPendingReviewTransactions() throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord
                .filter(Column("is_deleted") == false && Column("needs_review") == true)
                .order(Column("occurred_at").desc)
                .fetchAll(db)
        }
    }

    /// Cross-month aggregation of all family/personal bills carrying an event tag (e.g. 房子装修, 国庆旅游).
    func fetchEventTagSummaries() throws -> [EventTagSummary] {
        try dbPool.read { db in
            let txs = try TransactionRecord
                .filter(Column("is_deleted") == false && Column("event_tag") != "")
                .fetchAll(db)
            let grouped = Dictionary(grouping: txs, by: \.eventTag)
            return grouped.map { tag, list in
                let exp = list.filter { $0.type == .expense }.reduce(0) { $0 + $1.amountCents }
                let ref = list.filter { $0.type == .refund }.reduce(0) { $0 + $1.amountCents }
                return EventTagSummary(tag: tag, totalExpenseCents: max(0, exp - ref), count: list.count)
            }
            .sorted { $0.totalExpenseCents > $1.totalExpenseCents }
        }
    }

    /// Checks whether a transaction with same amount already exists within ±windowSeconds (used by CSV dedup).
    func hasDuplicateTransaction(amountCents: Int, occurredAt: Int64, windowSeconds: Int64 = 600) throws -> Bool {
        try dbPool.read { db in
            let count = try TransactionRecord
                .filter(Column("is_deleted") == false)
                .filter(Column("amount_cents") == amountCents)
                .filter(Column("occurred_at") >= occurredAt - windowSeconds && Column("occurred_at") <= occurredAt + windowSeconds)
                .fetchCount(db)
            return count > 0
        }
    }

    // MARK: - Mutations

    /// Inserts a transaction with 3-minute fingerprint deduplication.
    func insertTransaction(_ tx: TransactionRecord) throws -> (record: TransactionRecord, isDuplicate: Bool) {
        try dbPool.write { db in
            let windowStart = tx.occurredAt - 180
            let windowEnd = tx.occurredAt + 180
            if let existing = try TransactionRecord
                .filter(Column("is_deleted") == false)
                .filter(Column("amount_cents") == tx.amountCents)
                .filter(Column("occurred_at") >= windowStart && Column("occurred_at") <= windowEnd)
                .filter(Column("merchant") == tx.merchant || Column("fingerprint") == tx.fingerprint)
                .fetchOne(db) {
                return (existing, true)
            }
            try tx.insert(db)
            return (tx, false)
        }
    }

    func toggleTransactionLedger(id: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            let wasFamily = (tx.ledgerId == Self.familyLedgerID)
            tx.ledgerId = wasFamily ? Self.personalLedgerID : Self.familyLedgerID
            tx.movedOutOfFamilyAt = wasFamily ? now : nil
            tx.updatedAt = now
            try tx.update(db)

            let key = BillResolver.normalizeMerchantKey(tx.merchant)
            if !key.isEmpty {
                try upsertMerchantRule(db: db, key: key, categoryId: tx.categoryId, ledgerId: tx.ledgerId, now: now)
            }
            return tx
        }
    }

    func updateTransactionCategory(id: String, categoryId: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.categoryId = categoryId
            tx.updatedAt = now
            try tx.update(db)

            let key = BillResolver.normalizeMerchantKey(tx.merchant)
            if !key.isEmpty {
                try upsertMerchantRule(db: db, key: key, categoryId: categoryId, ledgerId: tx.ledgerId, now: now)
            }
            return tx
        }
    }

    func updateTransactionDetails(id: String, merchant: String, note: String, eventTag: String? = nil) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            let trimmedMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedMerchant.isEmpty {
                tx.merchant = trimmedMerchant
            }
            tx.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if let eventTag {
                tx.eventTag = eventTag.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            tx.needsReview = false
            tx.updatedAt = now
            try tx.update(db)
            return tx
        }
    }

    func acknowledgeTransaction(id: String, memberName: String, comment: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.partnerAckBy = memberName
            tx.partnerComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
            tx.updatedAt = now
            try tx.update(db)
            return tx
        }
    }

    func confirmTransactionReview(id: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.needsReview = false
            tx.updatedAt = now
            try tx.update(db)
            return tx
        }
    }

    func saveRecurringItem(_ item: RecurringItem) throws {
        try dbPool.write { db in
            try item.save(db)
        }
    }

    func softDeleteRecurringItem(id: String) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var item = try RecurringItem.fetchOne(db, key: id) else { return }
            item.isDeleted = true
            item.updatedAt = now
            try item.update(db)
        }
    }

    func saveSavingsGoal(_ goal: SavingsGoal) throws {
        try dbPool.write { db in
            try goal.save(db)
        }
    }

    func contributeToSavingsGoal(id: String, deltaCents: Int) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var goal = try SavingsGoal.fetchOne(db, key: id) else { return }
            goal.currentCents = max(0, goal.currentCents + deltaCents)
            goal.updatedAt = now
            try goal.update(db)
        }
    }

    func softDeleteSavingsGoal(id: String) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var goal = try SavingsGoal.fetchOne(db, key: id) else { return }
            goal.isDeleted = true
            goal.updatedAt = now
            try goal.update(db)
        }
    }

    func softDeleteTransaction(id: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.isDeleted = true
            tx.updatedAt = now
            try tx.update(db)
            return tx
        }
    }

    func restoreTransaction(id: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.isDeleted = false
            tx.updatedAt = now
            try tx.update(db)
            return tx
        }
    }

    func saveAccount(_ account: Account) throws {
        try dbPool.write { db in
            try account.save(db)
        }
    }

    func updateFamilyBudget(cents: Int) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var ledger = try Ledger.fetchOne(db, key: Self.familyLedgerID) else { return }
            ledger.monthlyBudgetCents = cents
            ledger.updatedAt = now
            try ledger.update(db)
        }
    }

    func upsertRemoteRecord(_ tx: TransactionRecord) throws {
        try dbPool.write { db in
            if let local = try TransactionRecord.fetchOne(db, key: tx.id),
               local.updatedAt > tx.updatedAt {
                return
            }
            try tx.save(db)
        }
    }

    func fetchAllFamilyTransactions() throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord
                .filter(Column("ledger_id") == Self.familyLedgerID)
                .fetchAll(db)
        }
    }

    /// Builds a privacy-sanitized snapshot for peer-to-peer sync.
    /// Any family bill paid via a private card strips accountId and masks paymentLabel.
    func makeSanitizedFamilySyncPacket() throws -> FamilySyncPacket {
        try dbPool.read { db in
            let allAccounts = try Account.fetchAll(db)
            let accountMap = Dictionary(uniqueKeysWithValues: allAccounts.map { ($0.id, $0) })
            let sharedAccounts = allAccounts.filter { $0.scope == .shared }
            let familyTxs = try TransactionRecord
                .filter(Column("ledger_id") == Self.familyLedgerID || Column("moved_out_of_family_at") != nil)
                .fetchAll(db)
                .map { tx -> TransactionRecord in
                    if tx.ledgerId != Self.familyLedgerID, let movedAt = tx.movedOutOfFamilyAt {
                        var tombstone = tx
                        tombstone.ledgerId = Self.familyLedgerID
                        tombstone.isDeleted = true
                        tombstone.accountId = nil
                        tombstone.updatedAt = movedAt
                        return tombstone
                    }
                    guard let accId = tx.accountId,
                          let acc = accountMap[accId],
                          acc.scope == .private else {
                        return tx
                    }
                    var sanitized = tx
                    sanitized.accountId = nil
                    sanitized.paymentLabel = "\(tx.paidByName)个人支付"
                    return sanitized
                }
            let familyLedger = try Ledger.fetchOne(db, key: Self.familyLedgerID)
            let recurring = try RecurringItem.fetchAll(db)
            let goals = try SavingsGoal.fetchAll(db)
            return FamilySyncPacket(
                senderMemberId: currentMemberId,
                senderName: currentMemberName,
                sharedAccounts: sharedAccounts,
                familyTransactions: familyTxs,
                familyBudgetCents: familyLedger?.monthlyBudgetCents ?? 800_000,
                familyBudgetUpdatedAt: familyLedger?.updatedAt ?? 1,
                recurringItems: recurring,
                savingsGoals: goals,
                sharedShortcutURL: UserDefaults.standard.string(forKey: "shortcut_icloud_link")
            )
        }
    }

    func applyFamilySyncPacket(_ packet: FamilySyncPacket) throws -> Int {
        var merged = 0
        try dbPool.write { db in
            for acc in packet.sharedAccounts where acc.scope == .shared {
                if let local = try Account.fetchOne(db, key: acc.id), local.updatedAt >= acc.updatedAt {
                    continue
                }
                try acc.save(db)
                merged += 1
            }

            for tx in packet.familyTransactions where tx.ledgerId == Self.familyLedgerID {
                if let local = try TransactionRecord.fetchOne(db, key: tx.id) {
                    // Preserve local private accountId if this phone originally created the transaction
                    if local.updatedAt >= tx.updatedAt { continue }
                    if local.paidByMemberId == currentMemberId && local.ledgerId == Self.personalLedgerID && tx.isDeleted {
                        continue
                    }
                    var updated = tx
                    if local.paidByMemberId == currentMemberId {
                        updated.accountId = local.accountId
                        updated.paymentLabel = local.paymentLabel
                    }
                    try updated.save(db)
                    merged += 1
                } else {
                    try tx.save(db)
                    merged += 1
                }
            }

            let remoteBudgetTs = packet.familyBudgetUpdatedAt ?? Int64(Date().timeIntervalSince1970)
            if var family = try Ledger.fetchOne(db, key: Self.familyLedgerID),
               remoteBudgetTs > family.updatedAt,
               family.monthlyBudgetCents != packet.familyBudgetCents {
                family.monthlyBudgetCents = packet.familyBudgetCents
                family.updatedAt = remoteBudgetTs
                try family.update(db)
                merged += 1
            }

            for item in packet.recurringItems ?? [] {
                if let local = try RecurringItem.fetchOne(db, key: item.id), local.updatedAt >= item.updatedAt {
                    continue
                }
                try item.save(db)
                merged += 1
            }

            for goal in packet.savingsGoals ?? [] {
                if let local = try SavingsGoal.fetchOne(db, key: goal.id), local.updatedAt >= goal.updatedAt {
                    continue
                }
                try goal.save(db)
                merged += 1
            }
        }
        if let url = packet.sharedShortcutURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           url.hasPrefix("https://www.icloud.com/shortcuts/"),
           (UserDefaults.standard.string(forKey: "shortcut_icloud_link") ?? "").isEmpty {
            UserDefaults.standard.set(url, forKey: "shortcut_icloud_link")
        }
        return merged
    }

    func exportFullBackupData() throws -> Data {
        let cfg = RemoteCloudSyncManager.shared.loadConfig()
        let archive = try dbPool.read { db in
            FullBackupArchive(
                version: 1,
                exportedAt: Int64(Date().timeIntervalSince1970),
                memberName: currentMemberName,
                ledgers: try Ledger.fetchAll(db),
                accounts: try Account.fetchAll(db),
                transactions: try TransactionRecord.fetchAll(db),
                merchantRules: try MerchantRule.fetchAll(db),
                recurringItems: try RecurringItem.fetchAll(db),
                savingsGoals: try SavingsGoal.fetchAll(db),
                remoteProvider: cfg.provider.rawValue,
                remoteEndpointURL: cfg.endpointURL,
                remoteApiKey: cfg.apiKey,
                remoteFamilyCode: cfg.familyCode
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    func importFullBackupData(_ data: Data) throws -> (txCount: Int, accountCount: Int) {
        let archive = try JSONDecoder().decode(FullBackupArchive.self, from: data)
        if !archive.memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentMemberName = archive.memberName
        }

        try dbPool.write { db in
            for ledger in archive.ledgers {
                if let local = try Ledger.fetchOne(db, key: ledger.id), local.updatedAt > ledger.updatedAt {
                    continue
                }
                try ledger.save(db)
            }
            for acc in archive.accounts {
                if let local = try Account.fetchOne(db, key: acc.id), local.updatedAt > acc.updatedAt {
                    continue
                }
                try acc.save(db)
            }
            for tx in archive.transactions {
                if let local = try TransactionRecord.fetchOne(db, key: tx.id), local.updatedAt > tx.updatedAt {
                    continue
                }
                try tx.save(db)
            }
            for rule in archive.merchantRules {
                if let local = try MerchantRule.fetchOne(db, key: rule.merchantKey), local.updatedAt > rule.updatedAt {
                    continue
                }
                try rule.save(db)
            }
            for item in archive.recurringItems ?? [] {
                if let local = try RecurringItem.fetchOne(db, key: item.id), local.updatedAt > item.updatedAt {
                    continue
                }
                try item.save(db)
            }
            for goal in archive.savingsGoals ?? [] {
                if let local = try SavingsGoal.fetchOne(db, key: goal.id), local.updatedAt > goal.updatedAt {
                    continue
                }
                try goal.save(db)
            }
        }

        let provider = RemoteSyncProvider(rawValue: archive.remoteProvider) ?? .customHTTP
        let restoredConfig = RemoteSyncConfig(
            provider: provider,
            endpointURL: archive.remoteEndpointURL,
            apiKey: archive.remoteApiKey,
            familyCode: archive.remoteFamilyCode
        )
        Task {
            await RemoteCloudSyncManager.shared.saveConfig(restoredConfig)
        }
        return (archive.transactions.count, archive.accounts.count)
    }

    private func upsertMerchantRule(db: Database, key: String, categoryId: String, ledgerId: String, now: Int64) throws {
        if var rule = try MerchantRule.fetchOne(db, key: key) {
            rule.categoryId = categoryId
            rule.defaultLedgerId = ledgerId
            rule.hitCount += 1
            rule.updatedAt = now
            try rule.update(db)
        } else {
            let rule = MerchantRule(
                merchantKey: key,
                categoryId: categoryId,
                defaultLedgerId: ledgerId,
                hitCount: 1,
                updatedAt: now
            )
            try rule.insert(db)
        }
    }
}
