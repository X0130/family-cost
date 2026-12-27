import Foundation
import GRDB

final class DatabaseManager {
    static let shared = DatabaseManager()
    static let appGroupID = "group.com.familycost.i4trial"
    static let familyLedgerID = "ledger_family_default"
    static let personalLedgerID = "ledger_personal_default"

    private var pool: DatabasePool?
    private(set) var startupError: String?
    private var dbPool: DatabasePool {
        get throws {
            guard let pool else { throw LedgerError(startupError ?? "账本未就绪") }
            return pool
        }
    }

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

    #if DEBUG
    init(testFile: URL) throws {
        let testPool = try DatabasePool(path: testFile.path)
        try migrator.migrate(testPool)
        pool = testPool
        try seedIfNeeded()
    }
    #endif

    private init() {
        let url = Self.resolveDatabaseURL()
        var config = Configuration()
        config.foreignKeysEnabled = true
        do {
            let existed = FileManager.default.fileExists(atPath: url.path)
            let opened = try DatabasePool(path: url.path, configuration: config)
            if existed {
                let migrated = try opened.read { db in
                    guard try db.tableExists("transactions") else { throw LedgerError("现有数据库缺少账单表，请检查或恢复快照") }
                    return try db.columns(in: "transactions").contains { $0.name == "duplicate_of" }
                }
                try Self.snapshot(opened, beside: url, migration: !migrated)
            }
            try migrator.migrate(opened)
            pool = opened
            try seedIfNeeded()
        } catch {
            pool = nil
            startupError = error.localizedDescription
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
        let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        return dir.appendingPathComponent(defaults.string(forKey: "activeDB") ?? "familycost.sqlite")
    }
    static func snapshots() throws -> [URL] {
        let folder = resolveDatabaseURL().deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("snapshot-") && $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func verify(_ url: URL) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try queue.read { db in
            guard try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok",
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil,
                  try db.tableExists("transactions"), try db.tableExists("accounts") else {
                throw LedgerError("快照完整性检查失败")
            }
        }
    }

    private static func snapshot(_ db: DatabasePool, beside url: URL, migration: Bool) throws {
        let previous = try snapshots().filter { !$0.lastPathComponent.contains("-upgrade-") }
        if !migration, let last = previous.first,
           let created = try last.resourceValues(forKeys: [.creationDateKey]).creationDate,
           Calendar.current.isDateInToday(created) { return }
        let kind = migration ? "upgrade" : "daily"
        let name = "snapshot-\(Int(Date().timeIntervalSince1970))-\(kind)-\(UUID().uuidString)"
        let temp = url.deletingLastPathComponent().appendingPathComponent(name + ".partial")
        try db.writeWithoutTransaction { connection in
            try connection.execute(sql: "VACUUM INTO ?", arguments: [temp.path])
        }
        try verify(temp)
        try FileManager.default.moveItem(at: temp, to: temp.deletingPathExtension().appendingPathExtension("sqlite"))
        if !migration {
            for old in previous.dropFirst(6) { try? FileManager.default.removeItem(at: old) }
        }
    }

    func prepareRecovery(_ snapshot: URL) throws {
        guard startupError != nil, try Self.snapshots().contains(snapshot) else { throw LedgerError("请选择已验证的快照") }
        try Self.verify(snapshot)
        let name = "recovered-\(UUID().uuidString).sqlite"
        let destination = snapshot.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.copyItem(at: snapshot, to: destination)
        let recovered = try DatabasePool(path: destination.path)
        try migrator.migrate(recovered)
        try Self.verify(destination)
        (UserDefaults(suiteName: Self.appGroupID) ?? .standard).set(name, forKey: "activeDB")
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
        migrator.registerMigration("v4_reconcile") { db in
            try db.execute(sql: """
                ALTER TABLE transactions ADD COLUMN category_revision INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE transactions ADD COLUMN details_revision INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE transactions ADD COLUMN ack_revision INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE transactions ADD COLUMN refund_of TEXT;
                ALTER TABLE transactions ADD COLUMN fee_cents INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE transactions ADD COLUMN duplicate_of TEXT;
                ALTER TABLE transactions ADD COLUMN unresolved_transfer INTEGER NOT NULL DEFAULT 0;
                UPDATE transactions SET unresolved_transfer=1, needs_review=1
                WHERE type='transfer' AND (account_id IS NULL OR target_account_id IS NULL OR account_id=target_account_id);
                CREATE INDEX idx_tx_match ON transactions(amount_cents,type,occurred_at);
                CREATE INDEX idx_tx_refund ON transactions(refund_of);
                """)
        }
        migrator.registerMigration("v5_fix_seed_keywords") { db in
            try db.execute(
                sql: "UPDATE accounts SET match_keywords = ? WHERE id = ? AND match_keywords = ?",
                arguments: [#"["8821"]"#, "acc_private_cmb", #"["8821","招商银行","招行"]"#]
            )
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
                    initialBalanceCents: 0,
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
                    initialBalanceCents: 0,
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
                    initialBalanceCents: 0,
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
                    matchKeywordsJSON: #"["8821"]"#,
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
                    initialBalanceCents: 0,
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
        return try fetchTransactions(scope: scope, interval: interval)
    }

    func fetchTransactions(scope: ViewScope, interval: DateInterval? = nil,
                           accountID: String? = nil, limit: Int? = nil) throws -> [TransactionRecord] {
        try dbPool.read { db in
            var request = TransactionRecord
                .filter(Column("is_deleted") == false)
                .filter(Column("duplicate_of") == nil && Column("unresolved_transfer") == false)
                .order(Column("occurred_at").desc, Column("id").desc)
            if let interval {
                let start = Int64(interval.start.timeIntervalSince1970)
                let end = Int64(interval.end.timeIntervalSince1970)
                request = request.filter(Column("occurred_at") >= start && Column("occurred_at") < end)
            }
            if let accountID {
                request = request.filter(Column("account_id") == accountID || Column("target_account_id") == accountID)
            }
            if let limit { request = request.limit(limit) }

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

            let rows = try Row.fetchAll(db, sql: """
                WITH valid AS (
                    SELECT * FROM transactions WHERE is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0
                ), changes AS (
                    SELECT account_id AS account, CASE WHEN type IN ('expense','transfer')
                        THEN -amount_cents-fee_cents ELSE amount_cents END AS delta FROM valid
                    UNION ALL
                    SELECT target_account_id, amount_cents FROM valid WHERE type='transfer'
                )
                SELECT account, SUM(delta) AS balance FROM changes WHERE account IS NOT NULL GROUP BY account
                """)
            var deltas: [String:Int] = [:]
            for row in rows { deltas[row["account"] as String] = row["balance"] }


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
                .filter(Column("duplicate_of") == nil && Column("unresolved_transfer") == false)
                .fetchAll(db)
            let grouped = Dictionary(grouping: txs, by: \.eventTag)
            return grouped.map { tag, list in
                return EventTagSummary(tag: tag, totalExpenseCents: list.reduce(0) { $0 + $1.netCost }, count: list.count)
            }
            .sorted { $0.totalExpenseCents > $1.totalExpenseCents }
        }
    }

    /// Strong order matches are skipped. Ambiguous copies remain available for review.
    func insertTransaction(_ tx: TransactionRecord, manual: Bool = false) throws -> (record: TransactionRecord, isDuplicate: Bool) {
        try dbPool.write { db in try Self.insert(tx, in: db, manual: manual) }
    }

    func insertBatch(_ records: [TransactionRecord]) throws -> (Int, Int) {
        try dbPool.write { db in
            var skipped = 0, review = 0
            for record in records {
                let result = try Self.insert(record, in: db, manual: false)
                if result.isDuplicate { skipped += 1 }
                else if result.record.needsReview { review += 1 }
            }
            return (skipped, review)
        }
    }

    private static func insert(_ input: TransactionRecord, in db: Database, manual: Bool) throws -> (record: TransactionRecord, isDuplicate: Bool) {
        var tx = input
        guard tx.amountCents > 0 else { throw LedgerError("金额必须大于零") }
        if let original = tx.refundOf {
            guard let expense = try TransactionRecord.fetchOne(db, key: original),
                  !expense.isDeleted, expense.type == .expense, expense.ledgerId == tx.ledgerId,
                  expense.duplicateOf == nil, tx.occurredAt >= expense.occurredAt else {
                throw LedgerError("原消费已变更或退款时间早于消费，请重新选择")
            }
            let used = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(amount_cents),0) FROM transactions WHERE refund_of=? AND is_deleted=0 AND duplicate_of IS NULL", arguments: [original]) ?? 0
            guard tx.amountCents <= expense.amountCents - used else { throw LedgerError("累计退款超过原消费") }
            tx.categoryId = expense.categoryId
            if tx.eventTag.isEmpty { tx.eventTag = expense.eventTag }
        }
        if tx.type == .transfer {
            tx.unresolvedTransfer = tx.accountId == nil || tx.targetAccountId == nil || tx.accountId == tx.targetAccountId
            if manual && tx.unresolvedTransfer { throw LedgerError("请选择两个不同的账户") }
            tx.needsReview = tx.needsReview || tx.unresolvedTransfer
        }
        if manual && tx.type == .transfer {
            guard let from = tx.accountId, let to = tx.targetAccountId,
                  let a = try Account.fetchOne(db, key: from), !a.isDeleted,
                  let b = try Account.fetchOne(db, key: to), !b.isDeleted else { throw LedgerError("转账账户已变更") }
        }
        if !manual {
            let strong = tx.fingerprint.hasPrefix("order:")
            if strong, let match = try TransactionRecord.fetchOne(db, sql: """
                SELECT * FROM transactions WHERE is_deleted=0 AND fingerprint=? AND type=? AND amount_cents=? AND occurred_at=?
                """, arguments: [tx.fingerprint,tx.type.rawValue,tx.amountCents,tx.occurredAt]) {
                return (match, true)
            }
            if let candidate = try TransactionRecord.fetchOne(db, sql: """
                SELECT * FROM transactions WHERE is_deleted=0 AND duplicate_of IS NULL
                AND amount_cents=? AND type=? AND occurred_at BETWEEN ? AND ?
                AND merchant=? AND paid_by_member_id=? AND ledger_id=?
                AND (account_id IS ? OR account_id IS NULL OR ? IS NULL)
                AND NOT (? AND fingerprint LIKE 'order:%' AND fingerprint<>?)
                ORDER BY ABS(occurred_at-?) LIMIT 1
                """, arguments: [tx.amountCents,tx.type.rawValue,tx.occurredAt-600,tx.occurredAt+600,
                    tx.merchant,tx.paidByMemberId,tx.ledgerId,tx.accountId,tx.accountId,strong,tx.fingerprint,tx.occurredAt]) {
                tx.duplicateOf = candidate.id
                tx.needsReview = true
            }
        }
        try tx.insert(db)
        return (tx, false)
    }

    func expenses(ledger: String) throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord.fetchAll(db, sql: "SELECT * FROM transactions WHERE ledger_id=? AND type='expense' AND is_deleted=0 AND duplicate_of IS NULL ORDER BY occurred_at DESC", arguments: [ledger])
        }
    }


    func transaction(id: String) throws -> TransactionRecord? {
        try dbPool.read { db in
            try TransactionRecord.filter(Column("id") == id && Column("is_deleted") == false).fetchOne(db)
        }
    }

    // Apply a sheet's changes in one write. A concurrent edit must never reverse a share decision.
    func saveEdit(original: TransactionRecord, draft: TransactionRecord, remember: Bool) throws -> TransactionRecord {
        try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: original.id),
                  !tx.isDeleted, tx == original else {
                throw LedgerError("账单已更新，请重新打开后再编辑")
            }
            let now = max(tx.updatedAt + 1, Int64(Date().timeIntervalSince1970))
            if draft.ledgerId != tx.ledgerId {
                try Self.checkLedgerChange(tx, in: db)
                tx.ledgerId = draft.ledgerId
                tx.movedOutOfFamilyAt = tx.ledgerId == Self.familyLedgerID ? nil : now
            }
            if draft.categoryId != tx.categoryId {
                guard tx.refundOf == nil else { throw LedgerError("请在原消费中修改关联退款的分类") }
                tx.categoryId = draft.categoryId
                tx.categoryRevision = now
                try Self.updateLinkedRefunds(for: tx, in: db)
            }
            let merchant = draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            if !merchant.isEmpty { tx.merchant = merchant }
            tx.note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
            tx.eventTag = draft.eventTag
            if tx.note != original.note || tx.eventTag != original.eventTag || tx.merchant != original.merchant {
                tx.detailsRevision = now
            }
            tx.needsReview = tx.unresolvedTransfer || tx.duplicateOf != nil
            tx.updatedAt = now
            try tx.update(db)
            if remember && tx.type == .expense {
                let key = BillResolver.normalizeMerchantKey(tx.merchant)
                try upsertMerchantRule(db: db, key: key, categoryId: tx.categoryId, ledgerId: tx.ledgerId, now: now)
            }
            return tx
        }
    }

    private static func checkLedgerChange(_ tx: TransactionRecord, in db: Database) throws {
        let linked = try Int.fetchOne(db, sql: "SELECT count(*) FROM transactions WHERE refund_of=? AND is_deleted=0",
                                      arguments: [tx.id]) ?? 0
        if tx.refundOf != nil || linked > 0 {
            throw LedgerError("已关联退款的交易不能单独切换账本")
        }
    }

    private static func updateLinkedRefunds(for tx: TransactionRecord, in db: Database) throws {
        guard tx.type == .expense else { return }
        try db.execute(sql: """
            UPDATE transactions SET category_id=?, category_revision=MAX(updated_at+1,?),
            updated_at=MAX(updated_at+1,?) WHERE refund_of=?
            """, arguments: [tx.categoryId, tx.categoryRevision, tx.categoryRevision, tx.id])
    }

    func toggleTransactionLedger(id: String, expectedLedger: String? = nil) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            guard !tx.isDeleted, expectedLedger == nil || expectedLedger == tx.ledgerId else {
                throw LedgerError("账单已更新，请重新查看")
            }
            try Self.checkLedgerChange(tx, in: db)
            let wasFamily = (tx.ledgerId == Self.familyLedgerID)
            tx.ledgerId = wasFamily ? Self.personalLedgerID : Self.familyLedgerID
            tx.movedOutOfFamilyAt = wasFamily ? max(now, tx.updatedAt + 1) : nil
            tx.updatedAt = max(now, tx.updatedAt + 1)
            try tx.update(db)

            let key = BillResolver.normalizeMerchantKey(tx.merchant)
            if tx.type == .expense && !key.isEmpty {
                try upsertMerchantRule(db: db, key: key, categoryId: tx.categoryId, ledgerId: tx.ledgerId, now: now)
            }
            return tx
        }
    }

    func updateTransactionCategory(id: String, categoryId: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            guard tx.refundOf == nil else { throw LedgerError("请在原消费中修改关联退款的分类") }
            tx.categoryId = categoryId
            tx.updatedAt = max(now, tx.updatedAt + 1)
            tx.categoryRevision = tx.updatedAt
            try tx.update(db)
            try Self.updateLinkedRefunds(for: tx, in: db)

            let key = BillResolver.normalizeMerchantKey(tx.merchant)
            if tx.type == .expense && !key.isEmpty {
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
            tx.needsReview = tx.unresolvedTransfer || tx.duplicateOf != nil
            tx.updatedAt = max(now, tx.updatedAt + 1)
            tx.detailsRevision = tx.updatedAt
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
            tx.updatedAt = max(now, tx.updatedAt + 1)
            tx.ackRevision = tx.updatedAt
            try tx.update(db)
            return tx
        }
    }

    func confirmTransactionReview(id: String, source: String? = nil, target: String? = nil) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            if tx.unresolvedTransfer {
                guard let source, let target, source != target,
                      let a = try Account.fetchOne(db, key: source), !a.isDeleted,
                      let b = try Account.fetchOne(db, key: target), !b.isDeleted else {
                    throw LedgerError("请选择不同的转出、转入账户")
                }
                tx.accountId = source
                tx.targetAccountId = target
                tx.paymentLabel = a.name
                tx.unresolvedTransfer = false
            }
            tx.duplicateOf = nil
            tx.needsReview = false
            tx.updatedAt = max(now, tx.updatedAt + 1)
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
            if (try Int.fetchOne(db, sql: "SELECT count(*) FROM transactions WHERE refund_of=? AND is_deleted=0", arguments: [id]) ?? 0) > 0 {
                throw LedgerError("请先处理关联退款")
            }
            tx.isDeleted = true
            tx.updatedAt = max(now, tx.updatedAt + 1)
            try tx.update(db)
            return tx
        }
    }

    func restoreTransaction(id: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id) else { return nil }
            tx.isDeleted = false
            tx.updatedAt = max(now, tx.updatedAt + 1)
            try tx.update(db)
            return tx
        }
    }

    func saveAccount(_ account: Account) throws {
        try dbPool.write { db in
            try account.save(db)
        }
    }

    func softDeleteAccount(id: String) throws -> Account? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var acc = try Account.fetchOne(db, key: id) else { return nil }
            acc.isDeleted = true
            acc.updatedAt = max(now, acc.updatedAt + 1)
            try acc.update(db)
            return acc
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

    private func mergeTransaction(_ incoming: TransactionRecord, db: Database) throws -> Bool {
        guard incoming.ledgerId == Self.familyLedgerID else { return false }
        var updated = incoming
        
        if let local = try TransactionRecord.fetchOne(db, key: incoming.id) {
            guard local.ledgerId == Self.familyLedgerID else { return false }
            if local.updatedAt == incoming.updatedAt {
                guard incoming.isDeleted && !local.isDeleted else { return false }
            } else if local.updatedAt > incoming.updatedAt { return false }
            if incoming.isDeleted {
                updated = local
                updated.isDeleted = true
                updated.updatedAt = incoming.updatedAt
            } else if local.paidByMemberId == currentMemberId {
                if incoming.accountId == nil && !local.unresolvedTransfer {
                    updated.accountId = local.accountId
                    updated.paymentLabel = local.paymentLabel
                }
                if incoming.targetAccountId == nil && !local.unresolvedTransfer { updated.targetAccountId = local.targetAccountId }
            }
        }
        try updated.save(db)
        return true
    }

    func upsertRemoteRecord(_ tx: TransactionRecord) throws {
        try dbPool.write { db in
            _ = try mergeTransaction(tx, db: db)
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
    // Fixed schema keeps old clients decodable. Never copy user content into a deletion.
    static func outbound(_ tx: TransactionRecord, shared: Set<String>) -> TransactionRecord {
        if tx.ledgerId != familyLedgerID || tx.isDeleted {
            return TransactionRecord(id: tx.id, ledgerId: familyLedgerID, accountId: nil, targetAccountId: nil,
                type: .expense, amountCents: 0, categoryId: "", merchant: "", note: "", occurredAt: 0,
                paidByMemberId: "", paidByName: "", paymentLabel: "", fingerprint: "", isDeleted: true,
                updatedAt: tx.movedOutOfFamilyAt ?? tx.updatedAt)
        }
        var result = tx
        if !shared.contains(tx.accountId ?? "") {
            result.accountId = nil
            result.paymentLabel = "个人支付"
        }
        if !shared.contains(tx.targetAccountId ?? "") { result.targetAccountId = nil }
        return result
    }
    func makeSanitizedFamilySyncPacket() throws -> FamilySyncPacket {
        try dbPool.read { db in
            let allAccounts = try Account.fetchAll(db)

            let sharedAccounts = allAccounts.filter { $0.scope == .shared }
            let sharedIDs = Set(sharedAccounts.map { $0.id })
            let familyTxs = try TransactionRecord
                .filter(Column("ledger_id") == Self.familyLedgerID || Column("moved_out_of_family_at") != nil)
                .fetchAll(db)
                .map { Self.outbound($0, shared: sharedIDs) }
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
                if try mergeTransaction(tx, db: db) { merged += 1 }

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

    func exportFullBackupData(includeSyncSettings: Bool = false) throws -> Data {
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
                remoteProvider: includeSyncSettings ? cfg.provider.rawValue : "",
                remoteEndpointURL: includeSyncSettings ? cfg.endpointURL : "",
                remoteApiKey: includeSyncSettings ? cfg.apiKey : "",
                remoteFamilyCode: includeSyncSettings ? cfg.familyCode : ""
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    func importFullBackupData(_ data: Data, restoreSettings: Bool = false) throws -> (txCount: Int, accountCount: Int) {
        let archive = try JSONDecoder().decode(FullBackupArchive.self, from: data)
        guard archive.version == 1 else { throw LedgerError("不支持的备份版本") }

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

        if !archive.memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { currentMemberName = archive.memberName }
        if restoreSettings && !archive.remoteProvider.isEmpty {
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
        }
        return (archive.transactions.count, archive.accounts.count)
    }

    func applyAICategoryIfUnedited(id: String, categoryId: String) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db, key: id),
                  !tx.isDeleted,
                  tx.categoryRevision == 0,
                  tx.categoryId == "other_expense" else {
                return nil
            }
            tx.categoryId = categoryId
            tx.updatedAt = max(now, tx.updatedAt + 1)
            try tx.update(db)
            return tx
        }
    }

    private func upsertMerchantRule(db: Database, key: String, categoryId: String, ledgerId: String, now: Int64) throws {
        if RemoteAIClassifier.isGenericMerchant(key) { return }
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
