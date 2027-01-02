import Foundation
import GRDB

enum PlanPaymentState: Equatable {
    case pending, recorded, linked, outdated, removed, similar
    var booked: Bool { self == .recorded || self == .linked }
}

struct CaptureConflict: Error, Identifiable {
    let incoming: TransactionRecord
    let existing: TransactionRecord
    var id: String { incoming.id + existing.id }
    var canFillAccount: Bool {
        (existing.id.hasPrefix("scheduled_") || existing.requiresAccount) &&
            existing.accountId == nil && incoming.accountId != nil &&
            existing.ledgerId == incoming.ledgerId && existing.paidByMemberId == incoming.paidByMemberId
    }
}

struct CaptureChoice {
    let existing: TransactionRecord
    let useExisting: Bool
}

struct PocketWrite {
    let bill: TransactionRecord
    let approved: PocketMatch
    var priorTransfer = ""
    var noticeID: String? = nil
    var pocketID: String? = nil
    var similar: [PocketNotice] = []
}

extension PocketNotice: FetchableRecord, PersistableRecord {
    static let databaseTableName = "pocket_notices"
}

extension TransactionRecord {
    fileprivate var isSyncCapture: Bool {
        !isDeleted && duplicateOf == nil && type != .transfer && refundOf == nil &&
        !paidByMemberId.isEmpty && amountCents > 0 && occurredAt >= 0 && occurredAt <= Int64.max - 600 &&
        captureChannel != nil
    }
    fileprivate var reviewPriority: (Int,Int,Int,Int64,String) {
        (separateFrom == nil ? 1 : 0, unresolvedTransfer ? 1 : 0,
         isBankNotice ? 2 : (fingerprint.hasPrefix("wallet:") || isPocketPayment) ? 1 : 0, occurredAt, id)
    }

    private var isPocketPayment:Bool {
        type == .expense && PocketSignal(self) != nil
    }

    // Only an order-backed receipt and a confirmed pocket expense can form
    // this pair. A nearby payment alone is never proof of a duplicate.
    fileprivate func matchesPocketReceipt(_ other:TransactionRecord) -> Bool {
        guard type == .expense, other.type == .expense,
              (isPocketPayment && other.fingerprint.hasPrefix("order:")) ||
              (other.isPocketPayment && fingerprint.hasPrefix("order:")),
              ledgerId == DatabaseManager.familyLedgerID, ledgerId == other.ledgerId,
              !paidByMemberId.isEmpty, paidByMemberId == other.paidByMemberId,
              let accountId, !accountId.isEmpty, accountId == other.accountId,
              amountCents == other.amountCents, occurredAt >= 0, other.occurredAt >= 0 else { return false }
        return abs(occurredAt - other.occurredAt) <= 90
    }

    var captureChannel:String? {
        if isPocketPayment { return "小荷包通知" }
        if isBankNotice { return "银行通知" }
        if fingerprint.hasPrefix("wallet:") { return "Apple Pay" }
        if fingerprint.hasPrefix("capture:") || fingerprint.hasPrefix("order:") { return "支付凭证" }
        return nil
    }

    // Query supplies the ledger, payer, amount, direction and ten-minute bounds.
    // An account or merchant label may differ between a receipt and a bank alert.
    func possibleCopy(of old:TransactionRecord, reviewedCapture:Bool = false) -> Bool {
        if isBankNotice && old.isBankNotice && fingerprint.hasPrefix("sms-local:") &&
            old.fingerprint.hasPrefix("sms-local:") && fingerprint != old.fingerprint { return false }
        if !isBankNotice && !old.isBankNotice && fingerprint.hasPrefix("order:") &&
            old.fingerprint.hasPrefix("order:") && fingerprint != old.fingerprint { return false }
        let seconds = abs(occurredAt - old.occurredAt)
        let sameMerchant = BillResolver.normalizeMerchantKey(merchant) == BillResolver.normalizeMerchantKey(old.merchant)
        if isPocketPayment || old.isPocketPayment {
            if matchesPocketReceipt(old) { return true }
            // Leave same-source notification matching to PocketSignal.
            if captureChannel != nil && old.captureChannel != nil { return false }
        }
        if type != .transfer, let channel = captureChannel, let other = old.captureChannel, channel != other {
            return seconds <= 90 || sameMerchant
        }
        if type == .transfer && targetAccountId != old.targetAccountId { return false }
        if reviewedCapture { return seconds <= 60 && sameMerchant && (type != .transfer || accountId == old.accountId) }
        return sameMerchant && (accountId == old.accountId || accountId == nil || old.accountId == nil)
    }

    func pocketKey(_ account:String) -> PocketKey {
        PocketKey(id:id,order:fingerprint.hasPrefix("order:") ? fingerprint : "",
                  cents:amountCents,type:type,date:occurredDate,merchant:merchant,
                  pocket:accountId == account || targetAccountId == account,
                  scheduled:id.hasPrefix("scheduled_"),missingTime:fingerprint.hasPrefix("pocket-day:"))
    }
}

final class DatabaseManager {
    static let shared = DatabaseManager()
    // The TestFlight app has its own sandbox. Only formatted widget totals are shared.
    #if FAMILY_TESTFLIGHT
    static var settings: UserDefaults { .standard }
    static var groupContainer: URL? { nil }
    #else
    private static let appGroupID = "group.com.familycost.i4trial"
    static var settings: UserDefaults { UserDefaults(suiteName: Self.appGroupID) ?? .standard }
    static var groupContainer: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) }
    #endif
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
        let defaults = Self.settings
        if let existing = defaults.string(forKey: "member_id") {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: "member_id")
        return generated
    }

    var currentMemberName: String {
        get {
            let defaults = Self.settings
            return defaults.string(forKey: "member_name") ?? "我"
        }
        set {
            let defaults = Self.settings
            defaults.set(newValue, forKey: "member_name")
        }
    }

    #if DEBUG || (targetEnvironment(simulator) && FAMILY_TESTFLIGHT)
    init(testFile: URL) throws {
        sendsAlerts = false
        let testPool = try DatabasePool(path: testFile.path)
        try migrator.migrate(testPool)
        pool = testPool
        try seedIfNeeded()
    }
    #endif

    private var sendsAlerts = true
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
                    return try db.tableExists("bill_events")
                }
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
                let change = UserDefaults.standard.string(forKey:"fc15_build") != build
                try Self.snapshot(opened, beside: url, migration: !migrated || change)
                UserDefaults.standard.set(build,forKey:"fc15_build")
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
        if let container = groupContainer {
            baseDir = container
        } else {
            baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        }
        let dir = baseDir.appendingPathComponent("FamilyCost", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = Self.settings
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
        let saved = temp.deletingPathExtension().appendingPathExtension("sqlite")
        let prefs = UserDefaults.standard.dictionaryRepresentation().filter { key,_ in
            key.hasPrefix("fc15_") || key.hasPrefix("fc_recurring_start_") || key.hasPrefix("fc_recent_account_") ||
            ["fc_theme_v13","fc_layout_v13","fc_category_catalog_v14","fc_personal_limit","fc_default_ledger","fc_favorites_v13","fc_alert_amount","shortcut_icloud_link","shortcut_sms_icloud_link"].contains(key)
        }
        if let data = try? PropertyListSerialization.data(fromPropertyList:prefs,format:.binary,options:0) {
            try? data.write(to:saved.appendingPathExtension("prefs"),options:[.atomic,.completeFileProtection])
        }
        if !migration {
            let keep = UserDefaults.standard.integer(forKey:"fc15_retention") == 30 ? 30 : 7
            for old in previous.dropFirst(keep-1) {
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.removeItem(at: old.appendingPathExtension("prefs"))
            }
        }
    }

    func checkpoint(force: Bool = false) throws {
        try Self.snapshot(dbPool,beside:Self.resolveDatabaseURL(),migration:force)
    }

    static func inspectSnapshot(_ url: URL) throws -> (Int,Int) {
        guard try snapshots().contains(url) else { throw LedgerError("快照已移除") }
        try verify(url)
        var config = Configuration()
        config.readonly = true
        return try DatabaseQueue(path:url.path,configuration:config).read { db in
            let rows = try Int.fetchOne(db,sql:"SELECT COUNT(*) FROM transactions WHERE is_deleted=0") ?? 0
            let accounts = try Int.fetchOne(db,sql:"SELECT COUNT(*) FROM accounts WHERE is_deleted=0") ?? 0
            return (rows,accounts)
        }
    }

    func migrateCategory(_ from: String, to destination: String) throws {
        let a = BillCategory.find(from), b = BillCategory.find(destination)
        guard a.id == from, b.id == destination, a.type == b.type, a.type == .expense || a.type == .income, from != destination else { throw LedgerError("只能合并同类型的不同分类") }
        try checkpoint(force:true)
        try dbPool.write { db in
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql:"UPDATE transactions SET category_id=?,category_revision=MAX(updated_at+1,?),updated_at=MAX(updated_at+1,?) WHERE category_id=?",arguments:[destination,now,now,from])
            try db.execute(sql:"UPDATE merchant_rules SET category_id=?,updated_at=MAX(updated_at+1,?) WHERE category_id=?",arguments:[destination,now,from])
            try db.execute(sql:"UPDATE local_plans SET category_id=?,updated_at=MAX(updated_at+1,?) WHERE category_id=?",arguments:[destination,now,from])
            try db.execute(sql:"UPDATE recurring_items SET category_id=?,updated_at=MAX(updated_at+1,?) WHERE category_id=?",arguments:[destination,now,from])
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
        Self.settings.set(name, forKey: "activeDB")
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
        migrator.registerMigration("v6_activity") { db in
            try db.execute(sql: """
                ALTER TABLE savings_goals ADD COLUMN deposits_json TEXT;
                CREATE TABLE bill_events (
                    seq INTEGER PRIMARY KEY, bill TEXT NOT NULL, stamp INTEGER NOT NULL, fields TEXT NOT NULL
                );
                CREATE INDEX bill_event_id ON bill_events(bill, seq);
                CREATE TABLE nas_receipts (bill TEXT PRIMARY KEY, stamp INTEGER NOT NULL, deleted INTEGER NOT NULL);
                CREATE TABLE recent_deletions (bill TEXT PRIMARY KEY, deleted_at INTEGER NOT NULL);
                CREATE TRIGGER bill_changes AFTER UPDATE ON transactions BEGIN
                    INSERT INTO bill_events(bill, stamp, fields)
                    SELECT NEW.id, NEW.updated_at,
                        CASE WHEN OLD.is_deleted != NEW.is_deleted THEN
                            CASE WHEN NEW.is_deleted THEN '删除' ELSE '恢复' END
                        ELSE trim(
                            CASE WHEN OLD.ledger_id != NEW.ledger_id THEN '账本 ' ELSE '' END ||
                            CASE WHEN OLD.amount_cents != NEW.amount_cents THEN '金额 ' ELSE '' END ||
                            CASE WHEN OLD.occurred_at != NEW.occurred_at THEN '时间 ' ELSE '' END ||
                            CASE WHEN OLD.account_id IS NOT NEW.account_id OR OLD.target_account_id IS NOT NEW.target_account_id THEN '账户 ' ELSE '' END ||
                            CASE WHEN OLD.category_id != NEW.category_id THEN '分类 ' ELSE '' END ||
                            CASE WHEN OLD.merchant != NEW.merchant THEN '商户 ' ELSE '' END ||
                            CASE WHEN OLD.note != NEW.note THEN '备注 ' ELSE '' END ||
                            CASE WHEN OLD.event_tag != NEW.event_tag THEN '标签 ' ELSE '' END ||
                            CASE WHEN OLD.needs_review != NEW.needs_review THEN '确认状态 ' ELSE '' END ||
                            CASE WHEN OLD.fee_cents != NEW.fee_cents THEN '手续费 ' ELSE '' END ||
                            CASE WHEN OLD.ack_revision != NEW.ack_revision THEN '留言 ' ELSE '' END) END;
                    DELETE FROM bill_events WHERE seq=last_insert_rowid() AND fields='';
                    DELETE FROM recent_deletions WHERE bill=NEW.id AND NEW.is_deleted=0;
                END;
                """)
        }
        migrator.registerMigration("v7_monthly_plans") { db in
            // Private schedules stay outside the table shared with family devices.
            try db.execute(sql: """
                ALTER TABLE recurring_items ADD COLUMN first_month INTEGER;
                ALTER TABLE recurring_items ADD COLUMN installment_count INTEGER;
                CREATE TABLE local_plans AS SELECT * FROM recurring_items WHERE 0;
                CREATE UNIQUE INDEX local_plan_id ON local_plans(id);
                CREATE TABLE plan_matches (period_id TEXT PRIMARY KEY NOT NULL, bill_id TEXT NOT NULL UNIQUE);
                """)
        }
        migrator.registerMigration("v8_plan_transfers") { db in
            try db.execute(sql: """
                ALTER TABLE recurring_items ADD COLUMN transfer_from_id TEXT;
                ALTER TABLE recurring_items ADD COLUMN transfer_to_id TEXT;
                ALTER TABLE local_plans ADD COLUMN transfer_from_id TEXT;
                ALTER TABLE local_plans ADD COLUMN transfer_to_id TEXT;
                """)
        }
        migrator.registerMigration("v9_pocket_notice_inbox") { db in
            try db.execute(sql:"""
                CREATE TABLE pocket_notices(
                    id TEXT PRIMARY KEY NOT NULL, pocket TEXT NOT NULL, member TEXT NOT NULL,
                    cents INTEGER NOT NULL CHECK(cents > 0), incoming INTEGER NOT NULL,
                    received INTEGER NOT NULL
                );
                """)
        }
        migrator.registerMigration("v10_family_pocket_review") { db in
            try db.execute(sql:"""
                CREATE TABLE pocket_closed(id TEXT PRIMARY KEY NOT NULL);
                ALTER TABLE transactions ADD COLUMN pocket_checker_id TEXT;
                ALTER TABLE transactions ADD COLUMN pocket_checked_by TEXT;
                ALTER TABLE transactions ADD COLUMN pocket_checked_at INTEGER;
                """)
        }
        migrator.registerMigration("v11_private_sms_keys") { db in
            // Advance the revision so family sync can replace an older plaintext key.
            try db.execute(sql:"""
                UPDATE transactions SET fingerprint='sms-event:' || id,
                    updated_at=CASE WHEN updated_at<9223372036854775807 THEN updated_at+1 ELSE updated_at END
                WHERE fingerprint GLOB 'order:sms_*'
                """)
        }
        migrator.registerMigration("v12_cross_channel_review") { db in
            try db.execute(sql:"""
                ALTER TABLE transactions ADD COLUMN separate_from TEXT;
                CREATE INDEX IF NOT EXISTS tx_duplicate_parent ON transactions(duplicate_of) WHERE duplicate_of IS NOT NULL;
                CREATE INDEX IF NOT EXISTS tx_review_window ON transactions
                    (ledger_id,paid_by_member_id,type,amount_cents,occurred_at)
                    WHERE is_deleted=0 AND duplicate_of IS NULL;
                """)
        }
        migrator.registerMigration("v13_family_capture_links") { db in
            _ = try Self.normalizeCaptureLinks(db)
        }
        migrator.registerMigration("v14_goal_net_assets") { db in
            try db.execute(sql:"ALTER TABLE savings_goals ADD COLUMN tracks_net_assets INTEGER")
            try db.execute(sql:"ALTER TABLE savings_goals ADD COLUMN tracking_updated_at INTEGER")
        }
        migrator.registerMigration("v15_pocket_payment") { db in
            try db.execute(sql:"ALTER TABLE pocket_notices ADD COLUMN payment INTEGER")
        }
        // Local only. The same family bill can arrive over NAS and LAN repeatedly.
        migrator.registerMigration("v16_expense_delivery") { db in
            try db.execute(sql:"ALTER TABLE transactions ADD COLUMN pocket_incoming INTEGER")
            try db.execute(sql:"CREATE TABLE expense_alerts(bill TEXT PRIMARY KEY NOT NULL, delivered INTEGER NOT NULL DEFAULT 0)")
        }
        migrator.registerMigration("v17_pending_pocket_receipt") { db in
            try db.execute(sql:"ALTER TABLE pocket_notices ADD COLUMN receiptOrder TEXT")
            try db.execute(sql:"ALTER TABLE pocket_notices ADD COLUMN receiptPrior TEXT")
            try db.execute(sql:"ALTER TABLE pocket_notices ADD COLUMN receiptPurpose TEXT")
        }
        return migrator
    }

    private func seedIfNeeded() throws {
        // Use epoch 1 for starter seeds so any real user edit or NAS cloud record always wins during sync/reinstall.
        let seedEpoch: Int64 = 1
        try dbPool.write { db in
            let ledgerCount = try Ledger.fetchCount(db)
            guard ledgerCount == 0 else { return }

            #if FAMILY_TESTFLIGHT
            let familyLimit = 0
            let personalLimit = 0
            #else
            let familyLimit = 800_000
            let personalLimit = 300_000
            #endif
            let family = Ledger(
                id: Self.familyLedgerID,
                name: "家庭共同账本",
                kind: .family,
                ckZoneName: CloudKitSyncManager.familyZoneName,
                monthlyBudgetCents: familyLimit,
                updatedAt: seedEpoch
            )
            let personal = Ledger(
                id: Self.personalLedgerID,
                name: "我的个人账本",
                kind: .personal,
                ckZoneName: nil,
                monthlyBudgetCents: personalLimit,
                updatedAt: seedEpoch
            )
            try family.insert(db)
            try personal.insert(db)

            #if !FAMILY_TESTFLIGHT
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
            #endif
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

    func receiptMembers() throws -> [String:String] {
        let me = currentMemberId
        var members = [me:currentMemberName]
        let rows = try dbPool.read { db in
            try Row.fetchAll(db,sql:"""
                SELECT paid_by_member_id,paid_by_name FROM transactions
                WHERE ledger_id=? AND is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0
                AND paid_by_member_id<>'' AND paid_by_name<>'' ORDER BY occurred_at DESC,id DESC
                """,arguments:[Self.familyLedgerID])
        }
        for row in rows {
            let id: String = row["paid_by_member_id"]
            if members[id] == nil { members[id] = row["paid_by_name"] as String }
        }
        return members
    }

    // Bind only on explicit selection in a family review. Neither
    // the screenshot name nor the order number is sent to the classification API.
    private func payerPreference(_ label:String) -> String {
        "fc_payer_" + PocketStatement.digest(currentMemberId + "|" + PaymentOrder.aliases(label).sorted().joined(separator:"|"))
    }
    func receiptPayerMatch(_ label:String, members:[String:String]) -> (id:String?, remembered:Bool) {
        let aliases = PaymentOrder.aliases(label)
        guard !aliases.isEmpty else { return (nil,false) }
        let matches = Set(members.keys.filter { !aliases.isDisjoint(with: PaymentOrder.aliases(members[$0] ?? "")) })
        // A receipt can append a legal name to a nickname already linked on
        // this phone. Conflicting names or mappings always require review.
        let remembered = Set((Array(aliases) + [label]).compactMap { candidate -> String? in
            guard let saved = Self.settings.string(forKey:payerPreference(candidate)), members[saved] != nil else { return nil }
            return saved
        })
        let candidates = matches.union(remembered)
        guard candidates.count == 1 else { return (nil,false) }
        return (candidates.first,!remembered.isEmpty)
    }
    func receiptPayer(_ label:String, members:[String:String]) -> String? {
        receiptPayerMatch(label,members:members).id
    }
    func rememberReceiptPayer(_ id:String,label:String) {
        guard !PaymentOrder.aliases(label).isEmpty else { return }
        Self.settings.set(id,forKey:payerPreference(label))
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
            let shared = try RecurringItem
                .filter(Column("is_deleted") == false)
                .order(Column("billing_day").asc)
                .fetchAll(db)
            let local = try RecurringItem.fetchAll(db, sql: "SELECT * FROM local_plans WHERE is_deleted=0")
            return (shared.filter { !$0.personal } + local.filter(\.personal)).map(\.restoredSchedule)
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

    func reviewOriginals(_ pending:[TransactionRecord]) throws -> [String:TransactionRecord] {
        let ids = Set(pending.compactMap(\.duplicateOf))
        guard !ids.isEmpty else { return [:] }
        return try dbPool.read { db in
            let rows = try TransactionRecord.filter(ids.contains(Column("id"))).fetchAll(db)
            let originals = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
            var result = [String:TransactionRecord]()
            for tx in pending {
                if let id = tx.duplicateOf, let old = originals[id], !old.isDeleted,
                   old.id != tx.id, old.duplicateOf == nil, old.ledgerId == tx.ledgerId { result[tx.id] = old }
            }
            return result
        }
    }

    /// Cross-month aggregation of all family/personal bills carrying an event tag (e.g. 房子装修, 国庆旅游).
    func fetchEventTagSummaries(scope: ViewScope = .all) throws -> [EventTagSummary] {
        try dbPool.read { db in
            let txs = try TransactionRecord
                .filter(Column("is_deleted") == false && Column("event_tag") != "")
                .filter(Column("duplicate_of") == nil && Column("unresolved_transfer") == false)
                .fetchAll(db)
            let grouped = Dictionary(grouping: txs.filter { scope.matches(family:$0.isFamilyBill) }, by: \.eventTag)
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

    // The same household order can come from a different phone, day of capture,
    // member, or CSV. Never use a private transaction to satisfy a family match.
    private static func familyOrder(_ db:Database,order:String,priorTransfer:String = "") throws -> TransactionRecord? {
        guard PaymentOrder.sharedID(order) != nil else { return nil }
        let prior = PaymentOrder.sharedID(priorTransfer) != nil ? priorTransfer : order
        return try TransactionRecord.fetchOne(db,sql:"""
            SELECT * FROM transactions WHERE ledger_id=? AND fingerprint IN (?,?) AND type IN ('expense','transfer')
            AND is_deleted=0 ORDER BY duplicate_of IS NOT NULL, type='expense' DESC, id LIMIT 1
            """,arguments:[familyLedgerID,order,prior])
    }
    func familyOrder(order:String,priorTransfer:String = "") throws -> TransactionRecord? {
        try dbPool.read { try Self.familyOrder($0,order:order,priorTransfer:priorTransfer) }
    }

    // An order match can propose a correction, never silently replace a payer
    // or turn a real transfer into a charge. Recheck the full reviewed record.
    func correctOrder(_ old:TransactionRecord, order:String, priorTransfer:String,
                      payer:String, name:String, purpose:String, category:String, account:Account?) throws -> TransactionRecord {
        try dbPool.write { db in
            guard !UserDefaults.standard.bool(forKey:"fc15_localOnly"), old.ledgerId == Self.familyLedgerID,
                  !old.isDeleted, old.duplicateOf == nil, !payer.isEmpty, !name.isEmpty,
                  try Self.familyOrder(db,order:order,priorTransfer:priorTransfer) == old else {
                throw LedgerError("原账单已变更，请重新核对")
            }
            var tx = old
            if old.type == .transfer {
                guard !purpose.isEmpty, BillCategory.find(category).type == .expense,
                      old.feeCents == 0, old.refundOf == nil else { throw LedgerError("请在原账单中核对转账和手续费") }
                if let account {
                    guard account.scope == .shared, account.ledgerId == Self.familyLedgerID,
                          !account.isDeleted, !WalletPrefs.archived.contains(account.id),
                          try Account.fetchOne(db,key:account.id) == account else { throw LedgerError("付款账户已变更") }
                }
                tx.type = .expense
                tx.fingerprint = order
                tx.merchant = purpose
                tx.accountId = account?.id
                tx.paymentLabel = account?.name ?? "未关联账户"
                tx.targetAccountId = nil
                tx.categoryId = category
                tx.unresolvedTransfer = false
                tx.needsReview = false
            }
            tx.paidByMemberId = payer
            tx.paidByName = name
            tx.updatedAt = max(old.updatedAt+1,Int64(Date().timeIntervalSince1970))
            if old.type == .transfer { tx.categoryRevision = tx.updatedAt }
            try Self.validateAmounts(tx,in:db)
            try tx.update(db)
            return tx
        }
    }

    func insertScreenshot(_ input: TransactionRecord,priorTransfer:String = "") throws -> (record:TransactionRecord,isDuplicate:Bool) {
        try insertAutomated(input,screenshot:true,priorTransfer:priorTransfer)
    }

    func insertAutomated(_ input:TransactionRecord,screenshot:Bool = false,priorTransfer:String = "") throws
        -> (record:TransactionRecord,isDuplicate:Bool) {
        try dbPool.write { db in
            let local = UserDefaults.standard.bool(forKey:"fc15_localOnly")
            if local && input.ledgerId != Self.personalLedgerID ||
               screenshot && (input.type == .transfer || (!local && input.ledgerId != Self.familyLedgerID)) {
                throw LedgerError("账本已切换，请重新识别")
            }
            var tx = input
            if tx.type != .transfer {
                let account = try tx.accountId.flatMap { try Account.fetchOne(db,key:$0) }
                // A bank SMS can refer to a private card used to pay for a family bill.
                let valid = account.map { card in
                    !card.isDeleted && !WalletPrefs.archived.contains(card.id) &&
                    ((card.ledgerId == tx.ledgerId && (card.scope == .shared) == (tx.ledgerId == Self.familyLedgerID)) ||
                     (!screenshot && !local && card.scope == .private))
                } ?? false
                if !valid {
                    tx.accountId = nil
                    tx.paymentLabel = "未关联账户"
                    tx.unresolvedTransfer = true
                    tx.needsReview = true
                }
            }
            try Self.validateAmounts(tx,in:db)
            let result = try Self.insert(tx,in:db,manual:false,priorTransfer:priorTransfer)
            if !result.isDuplicate { try queueExpenses([result.record],in:db) }
            return result
        }
    }

    private static func nearbyBills(_ db:Database,_ tx:TransactionRecord) throws -> [TransactionRecord] {
        try TransactionRecord.fetchAll(db,sql:"""
            SELECT * FROM transactions WHERE is_deleted=0 AND duplicate_of IS NULL
              AND amount_cents=? AND type=? AND occurred_at BETWEEN ? AND ?
              AND paid_by_member_id=? AND ledger_id=? AND id<>?
            ORDER BY unresolved_transfer, ABS(occurred_at-?), id
            """,arguments:[tx.amountCents,tx.type.rawValue,tx.occurredAt-600,tx.occurredAt+600,
                           tx.paidByMemberId,tx.ledgerId,tx.id,tx.occurredAt])
    }

    private static func possibleCopy(_ db:Database,_ tx:TransactionRecord,reviewedCapture:Bool = false) throws -> TransactionRecord? {
        try nearbyBills(db,tx).first { tx.possibleCopy(of:$0,reviewedCapture:reviewedCapture) }
    }

    // The reverse of matches(_:item:month:). Never merge an equal payment without confirmation.
    private static func nearbyPlan(_ db: Database, _ tx: TransactionRecord) throws -> TransactionRecord? {
        if tx.type == .transfer, !tx.id.hasPrefix("scheduled_"),
           let from = tx.accountId, let to = tx.targetAccountId, from != to,
           let span = ScheduleMath.matchWindow(around:tx.occurredDate) {
            return try scheduledTransfer(db,tx:tx,from:from,to:to,span:span)
        }
        guard tx.type == .expense, !tx.id.hasPrefix("scheduled_"),
              let interval = ScheduleMath.matchWindow(around:tx.occurredDate) else { return nil }
        return try TransactionRecord.fetchOne(db,sql:"""
            SELECT * FROM transactions WHERE ledger_id=? AND type='expense' AND amount_cents=?
              AND is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0
              AND id GLOB 'scheduled_*' AND occurred_at>=? AND occurred_at<?
            ORDER BY ABS(occurred_at-?), id LIMIT 1
            """,arguments:[tx.ledgerId,tx.amountCents,Int64(interval.start.timeIntervalSince1970),
                           Int64(interval.end.timeIntervalSince1970),tx.occurredAt])
    }

    private static func scheduledTransfer(_ db:Database,tx:TransactionRecord,from:String,to:String,span:DateInterval) throws -> TransactionRecord? {
        try TransactionRecord.fetchOne(db,sql:"""
            SELECT * FROM transactions WHERE ledger_id=? AND type='transfer' AND amount_cents=?
              AND account_id=? AND target_account_id=? AND is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0
              AND id GLOB 'scheduled_*' AND occurred_at>=? AND occurred_at<?
            ORDER BY ABS(occurred_at-?),id LIMIT 1
            """,arguments:[tx.ledgerId,tx.amountCents,from,to,Int64(span.start.timeIntervalSince1970),
                           Int64(span.end.timeIntervalSince1970),tx.occurredAt])
    }

    // A conflict rolls back the entire batch. On retry, validate the original snapshot again.
    func insertReviewedCapture(_ rows: [TransactionRecord], choices: [String:CaptureChoice], legacy:[String:String] = [:]) throws
        -> (inserted:[TransactionRecord], updated:[TransactionRecord]) {
        try dbPool.write { db in
            var inserted = [TransactionRecord]()
            var updated = [TransactionRecord]()
            for var tx in rows {
                if tx.ledgerId == Self.familyLedgerID, tx.type == .expense,
                   let old = try Self.familyOrder(db,order:tx.fingerprint,priorTransfer:legacy[tx.fingerprint] ?? "") {
                    guard tx.amountCents == old.amountCents else { throw LedgerError("该订单已记录但金额不同，请核对原账单") }
                    continue
                }
                try Self.validateAmounts(tx,in:db)
                for key in [tx.accountId,tx.targetAccountId].compactMap({$0}) {
                    guard let account = try Account.fetchOne(db,key:key), !account.isDeleted,
                          account.ledgerId == tx.ledgerId, !WalletPrefs.archived.contains(key),
                          (account.scope == .shared) == (tx.ledgerId == Self.familyLedgerID) else {
                        throw LedgerError("账户已变更，请重新选择")
                    }
                }
                let same = try Self.possibleCopy(db,tx,reviewedCapture:true)
                let candidate = try same ?? Self.nearbyPlan(db,tx)
                if let decision = choices[tx.id] {
                    guard candidate == decision.existing else { throw LedgerError("原账单已变更，请重新核对。") }
                    if decision.useExisting {
                        var old = decision.existing
                        if CaptureConflict(incoming:tx,existing:old).canFillAccount {
                            old.accountId = tx.accountId
                            old.paymentLabel = tx.paymentLabel
                            old.updatedAt = max(old.updatedAt + 1,Int64(Date().timeIntervalSince1970))
                            old.detailsRevision = old.updatedAt
                            if old.requiresAccount {
                                let card = try Self.reviewAccount(db,id:tx.accountId,ledger:old.ledgerId)
                                old.paymentLabel = card.name
                                old.unresolvedTransfer = false
                                old.needsReview = false
                            }
                            try old.update(db)
                            updated.append(old)
                        }
                        continue
                    }
                    tx.separateFrom = decision.existing.id
                } else if let candidate {
                    throw CaptureConflict(incoming:tx,existing:candidate)
                }
                let result = try Self.insert(tx,in:db,manual:true)
                if !result.isDuplicate { inserted.append(result.record) }
            }
            return (inserted,updated)
        }
    }

    func insertBatch(_ records: [TransactionRecord], legacy:[String:String] = [:]) throws -> (Int, Int) {
        try dbPool.write { db in
            var skipped = 0, review = 0
            for record in records {
                let result = try Self.insert(record, in: db, manual: false, priorTransfer:legacy[record.fingerprint] ?? "")
                if result.isDuplicate { skipped += 1 }
                else if result.record.needsReview { review += 1 }
            }
            return (skipped, review)
        }
    }

    // Recheck inside the same writer transaction as the entire batch. A family sync
    // while the review sheet is open must not silently change the approved result.
    // The inbox is synchronized separately from posted bills.
    func enqueuePocketNotice(_ notice:PocketNotice) throws {
        try dbPool.write { db in
            guard try !Self.pocketClosed(db,id:notice.id) else { return }
            try notice.insert(db)
        }
    }

    // Claim a screenshot on the same writer as other imports and confirmations.
    func enqueuePocketReceipt(_ receipt: PocketNotice) throws -> Bool {
        try dbPool.write { db in
            guard let key = receipt.receiptOrder, PocketNotice.receiptID(key) == receipt.id,
                  try Self.familyOrder(db,order:key,priorTransfer:receipt.receiptPrior ?? "") == nil,
                  try !Self.pocketClosed(db,id:receipt.id) else { return false }
            if let previous = try PocketNotice.fetchOne(db,key:receipt.id) {
                guard previous.cents == receipt.cents else { throw LedgerError("同一订单的金额不一致，请核对原截图") }
                return true
            }
            try receipt.insert(db)
            return true
        }
    }

    private static func pocketClosed(_ db:Database,id:String) throws -> Bool {
        try String.fetchOne(db,sql:"SELECT id FROM pocket_closed WHERE id=?",arguments:[id]) != nil
    }

    @discardableResult
    private static func closePocket(_ db:Database,id:String) throws -> Bool {
        let removed = try PocketNotice.deleteOne(db,key:id)
        try db.execute(sql:"INSERT OR IGNORE INTO pocket_closed(id) VALUES (?)",arguments:[id])
        return removed || db.changesCount > 0
    }

    private static func applyInbox(_ records:[TransactionRecord],db:Database) throws -> Int {
        var changes = 0
        for row in records {
            if row.ledgerId == familyLedgerID && row.id.hasPrefix(PocketWire.billPrefix) {
                let id = String(row.id.dropFirst(PocketWire.billPrefix.count))
                if UUID(uuidString:id) != nil, try closePocket(db,id:id) { changes += 1 }
            } else if let id = PocketWire.identifier(row) {
                if row.updatedAt == 2 {
                    if try closePocket(db,id:id) { changes += 1 }
                } else if let notice = PocketWire.pending(row), try !pocketClosed(db,id:id),
                          try PocketNotice.fetchOne(db,key:id) == nil {
                    try notice.insert(db)
                    changes += 1
                }
            }
        }
        return changes
    }

    func pendingPocketNotices() throws -> [PocketNotice] {
        try dbPool.read { db in
            try PocketNotice.fetchAll(db,sql:"SELECT * FROM pocket_notices ORDER BY received DESC,rowid DESC")
        }
    }

    // Validate the exact snapshot under the same write lock as the bill.
    // Notices arriving after the sheet opened must stay available for review.
    private static func closeRelated(_ db:Database,first:PocketNotice,similar:[PocketNotice]) throws {
        for sibling in similar {
            guard sibling.id != first.id, PocketSignal(first).near(PocketSignal(sibling)),
                  try PocketNotice.fetchOne(db,key:sibling.id) == sibling,
                  try !pocketClosed(db,id:sibling.id) else {
                throw LedgerError("家人已处理部分通知，请返回列表重新核对。")
            }
            _ = try closePocket(db,id:sibling.id)
        }
    }

    // An undo window can contain unrelated notices. Close only the exact
    // snapshots the user dismissed, including after a concurrent family sync.
    func ignorePocketNotices(_ rows:[PocketNotice]) throws {
        try dbPool.write { db in
            for row in rows {
                guard let current = try PocketNotice.fetchOne(db,key:row.id) else { continue }
                guard current == row else { throw LedgerError("通知已变化，请刷新后再核对") }
                _ = try Self.closePocket(db,id:row.id)
            }
        }
    }

    func ignorePocketNotice(_ id:String,similar:[PocketNotice] = []) throws {
        try dbPool.write { db in
            guard let first = try PocketNotice.fetchOne(db,key:id) else {
                throw LedgerError("这条通知已处理。")
            }
            try Self.closeRelated(db,first:first,similar:similar)
            _ = try Self.closePocket(db,id:id)
        }
    }

    func pendingPocketCount() throws -> Int {
        try dbPool.read { db in try PocketNotice.fetchCount(db) }
    }

    func pocketHistory() throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord.fetchAll(db,sql:"""
                SELECT * FROM transactions WHERE ledger_id=? AND is_deleted=0 AND duplicate_of IS NULL
                AND (unresolved_transfer=0 OR (type='transfer' AND fingerprint LIKE 'order:%'))
                ORDER BY occurred_at DESC,id DESC
                """,arguments:[Self.familyLedgerID])
        }
    }

    func recheckPocket(_ original:TransactionRecord,payer:String,pocket:String,counter:String?,category:String) throws -> TransactionRecord {
        guard let name = try receiptMembers()[payer] else { throw LedgerError("请选择家庭成员") }
        return try dbPool.write { db in
            guard var row = try TransactionRecord.fetchOne(db,key:original.id), row == original,
                  row.canRecheckPocket else { throw LedgerError("账单已变化，请重新打开核对") }
            func shared(_ id:String) throws -> Account {
                guard let account = try Account.fetchOne(db,key:id),
                      account.scope == .shared, account.ledgerId == Self.familyLedgerID,
                      !account.isDeleted, !WalletPrefs.archived.contains(id) else { throw LedgerError("请重选有效的家庭账户") }
                return account
            }
            let wallet = try shared(pocket)
            guard wallet.isAlipayPocket, pocket != counter else { throw LedgerError("请检查转入和转出账户") }
            let other = try counter.map(shared)
            let cards = try Account.fetchAll(db).filter { $0.scope == .shared && $0.isAlipayPocket }
            guard let incoming = row.pocketDirection(cards) else {
                throw LedgerError("这笔旧转账无法确定原始方向，请在账单详情中编辑")
            }
            row.pocketIncoming = incoming
            let source = incoming ? (other ?? wallet) : wallet
            let kind:TransactionType = other == nil ? (incoming ? .income : .expense) : .transfer
            if kind != row.type || source.id != row.accountId || payer != row.paidByMemberId {
                try Self.checkLedgerChange(row,in:db)
                guard row.feeCents == 0 else { throw LedgerError("请先核对原单手续费") }
            }
            guard kind == .transfer || (BillCategory.find(category).id == category && BillCategory.find(category).type == kind)
            else { throw LedgerError("请重新选择分类") }
            if (kind != row.type || row.merchant.hasPrefix("小荷包 · ")) && row.merchant.hasPrefix("小荷包") {
                row.merchant = kind == .transfer ? (incoming ? "小荷包转入" : "小荷包转出") : "小荷包 · " + BillCategory.find(category).name
            }
            row.type = kind
            row.accountId = source.id
            row.targetAccountId = other == nil ? nil : (incoming ? wallet.id : other?.id)
            row.paymentLabel = source.name
            row.categoryId = kind == .transfer ? "transfer" : category
            row.paidByMemberId = payer
            row.paidByName = name
            row.pocketCheckerID = currentMemberId
            row.pocketCheckedBy = currentMemberName
            row.pocketCheckedAt = Int64(Date().timeIntervalSince1970 * 1000)
            row.updatedAt = max(original.updatedAt + 1,Int64(Date().timeIntervalSince1970))
            row.detailsRevision = row.updatedAt
            row.categoryRevision = row.updatedAt
            try Self.validateAmounts(row,in:db)
            try row.update(db)
            if original.categoryId != row.categoryId { try Self.updateLinkedRefunds(for:row,in:db) }
            if original.type != .expense { try queueExpenses([row],in:db) }
            return row
        }
    }

    func insertPocket(_ edits:[PocketWrite], account:Account, additional:[Account] = []) throws -> [TransactionRecord] {
        let checker = currentMemberId, checkerName = currentMemberName
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        return try dbPool.write { db in
            let archived = WalletPrefs.archived
            guard !edits.isEmpty else { throw LedgerError("请选择需要确认的通知") }
            var pockets = [String:Account]()
            for item in [account] + additional {
                guard !item.isDeleted, item.scope == .shared, item.isAlipayPocket,
                      item.ledgerId == Self.familyLedgerID, !archived.contains(item.id),
                      try Account.fetchOne(db,key:item.id) == item else {
                    throw LedgerError("小荷包账户已变更，请重新核对")
                }
                pockets[item.id] = item
            }
            let defaultID = account.id
            let rows = try TransactionRecord.fetchAll(db,sql:"""
                SELECT * FROM transactions WHERE ledger_id=? AND is_deleted=0
                    AND duplicate_of IS NULL AND unresolved_transfer=0
                """,arguments:[Self.familyLedgerID])
            var indices = [String:PocketIndex]()
            for id in pockets.keys {
                var index = PocketIndex()
                for row in rows { index.add(row.pocketKey(id)) }
                indices[id] = index
            }
            let groupedIDs = edits.count > 1 ? Set(PocketGroup.make(try PocketNotice.fetchAll(db))
                .filter(\.combined).flatMap { $0.all.map(\.id) }) : Set<String>()
            var saved = [TransactionRecord]()
            for edit in edits {
                guard let account = pockets[edit.pocketID ?? defaultID] else { throw LedgerError("请重新选择小荷包") }
                var tx = edit.bill
                tx.pocketCheckerID = checker
                tx.pocketCheckedBy = checkerName
                tx.pocketCheckedAt = time
                // Claim atomically with the bill. Any validation error also restores the draft.
                if let id = edit.noticeID {
                    tx.id = PocketWire.billPrefix + id
                    guard let pending = try PocketNotice.fetchOne(db,key:id),
                          pending.cents == tx.amountCents,
                          pending.incoming == (tx.type == .income || tx.targetAccountId == account.id),
                          try TransactionRecord.fetchOne(db,key:tx.id) == nil,
                          try !Self.pocketClosed(db,id:id) else {
                        throw LedgerError("所选通知已处理或发生变化，未重复入账。")
                    }
                    if edit.similar.isEmpty && groupedIDs.contains(id) {
                        throw LedgerError("收到新的相似通知，请刷新后单独核对。")
                    }
                    // The original receipt time is shared by every checker, even across months.
                    guard pending.received <= time / 1000 else { throw LedgerError("通知时间晚于本机时间，请检查系统时间或稍后重试。") }
                    tx.pocketIncoming = pending.incoming
                    tx.occurredAt = pending.received
                    let signal = PocketSignal(pending)
                    let similar = signal.candidates(in:rows + saved)
                    guard similar.isSubset(of:edit.approved.possible) else {
                        throw LedgerError("「" + pending.pocket + "」有相近通知，本次未入账。请单独核对 " + MoneyFormat.yuan(fromCents:pending.cents) + "。")
                    }
                    if let order = pending.receiptOrder {
                        guard edits.count == 1, edit.similar.isEmpty, tx.fingerprint == order,
                              edit.priorTransfer == pending.receiptPrior else {
                            throw LedgerError("截图订单需单独核对")
                        }
                    } else {
                        tx.fingerprint = similar.isEmpty ? signal.fingerprint : signal.retained
                    }
                    try Self.closeRelated(db,first:pending,similar:edit.similar)
                    try Self.closePocket(db,id:id)
                }
                guard tx.ledgerId == Self.familyLedgerID, !tx.isDeleted, tx.duplicateOf == nil,
                      !tx.paidByMemberId.isEmpty, !tx.merchant.isEmpty, tx.occurredAt <= Int64(Date().timeIntervalSince1970),
                      tx.accountId == account.id || (tx.type == .transfer && tx.targetAccountId == account.id) else {
                    throw LedgerError("请核对补录账户、时间和成员")
                }
                if tx.type == .transfer {
                    let counter = tx.accountId == account.id ? tx.targetAccountId : tx.accountId
                    guard let id = counter, id != account.id, !archived.contains(id),
                          let other = try Account.fetchOne(db,key:id), !other.isDeleted,
                          other.scope == .shared, other.ledgerId == Self.familyLedgerID else {
                        throw LedgerError("请选择另一个有效的家庭账户")
                    }
                } else if tx.targetAccountId != nil { throw LedgerError("请核对收支账户") }
                var key = tx.pocketKey(account.id)
                key.priorTransfer = edit.priorTransfer
                let match = indices[account.id,default:PocketIndex()].match(key)
                guard !edit.approved.exact, !match.exact, match.possible.isSubset(of:edit.approved.possible) else {
                    throw LedgerError("「" + account.name + "」有同额相近账单，本次未入账。请单独核对这笔 " + MoneyFormat.yuan(fromCents:tx.amountCents) + "。")
                }
                // A local decision to keep both must also survive the other phone's merge.
                if !edit.approved.possible.isEmpty, let kept = (rows + saved).first(where: {
                    edit.approved.possible.contains($0.id) && tx.matchesPocketReceipt($0)
                }) {
                    tx.separateFrom = kept.id
                }
                // Never overwrite a tombstone or a transaction moved to a private book.
                if try TransactionRecord.fetchOne(db,key:tx.id) != nil { tx.id = UUID().uuidString }
                try Self.validateAmounts(tx,in:db)
                let result = try Self.insert(tx,in:db,manual:true,priorTransfer:edit.priorTransfer)
                guard !result.isDuplicate else { throw LedgerError("家庭账本中已有该订单，本次未写入。请重新核对。") }
                let row = result.record
                saved.append(row)
                for id in pockets.keys { indices[id,default:PocketIndex()].add(row.pocketKey(id)) }
            }
            try queueExpenses(saved,in:db)
            return saved
        }
    }

    private static func insert(_ input: TransactionRecord, in db: Database, manual: Bool, priorTransfer:String = "") throws -> (record: TransactionRecord, isDuplicate: Bool) {
        var tx = input
        guard tx.amountCents > 0 else { throw LedgerError("金额必须大于零") }
        if tx.ledgerId == familyLedgerID, tx.type == .expense || tx.type == .transfer,
           let id = PaymentOrder.sharedID(tx.fingerprint) {
            if let old = try familyOrder(db,order:tx.fingerprint,priorTransfer:priorTransfer) {
                guard tx.amountCents == old.amountCents else { throw LedgerError("订单号相同但金额不同，未重复入账，请核对原账单") }
                return (old,true)
            }
            if let old = try TransactionRecord.fetchOne(db,key:id) {
                guard old.ledgerId == familyLedgerID && old.isDeleted else {
                    throw LedgerError("这笔订单已调整过归属，请核对原账单")
                }
                throw LedgerError("这笔订单已删除，请到最近删除中恢复")
            }
            tx.id = id
        }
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
            let strong = !tx.isBankNotice && tx.fingerprint.hasPrefix("order:")
            if strong, let match = try TransactionRecord.fetchOne(db, sql: """
                SELECT * FROM transactions WHERE is_deleted=0 AND fingerprint=? AND type=? AND amount_cents=? AND occurred_at=? AND ledger_id=?
                """, arguments: [tx.fingerprint,tx.type.rawValue,tx.amountCents,tx.occurredAt,tx.ledgerId]) {
                return (match, true)
            }
            if let candidate = try possibleCopy(db,tx) {
                tx.duplicateOf = candidate.id
                tx.needsReview = true
            }
            else if let planned = try nearbyPlan(db,tx) {
                tx.duplicateOf = planned.id
                tx.needsReview = true
            }
        }
        try tx.insert(db)
        return (tx, false)
    }

    private static func matches(_ db: Database, item: RecurringItem, month: Date) throws -> [TransactionRecord] {
        guard let due = item.due(in:month), let window = ScheduleMath.matchWindow(around:due),
              let period = Calendar.current.dateInterval(of:item.cycle == .yearly ? .year : .month, for:month)
        else { return [] }
        if item.isTransfer {
            return try transferMatches(db,item:item,month:month,due:due,window:window,period:period)
        }
        return try TransactionRecord.fetchAll(db, sql: """
            SELECT * FROM transactions WHERE ledger_id=? AND is_deleted=0 AND type='expense'
              AND amount_cents=? AND ((merchant=? AND occurred_at>=? AND occurred_at<?)
                OR (occurred_at>=? AND occurred_at<?))
              AND duplicate_of IS NULL AND unresolved_transfer=0 AND id NOT GLOB 'scheduled_*'
              AND NOT EXISTS (SELECT 1 FROM plan_matches WHERE bill_id=transactions.id AND period_id<>?)
            ORDER BY ABS(occurred_at-?), id
            """, arguments: [item.ledgerID,item.amountCents,item.name,
                Int64(period.start.timeIntervalSince1970),Int64(period.end.timeIntervalSince1970),
                Int64(window.start.timeIntervalSince1970),Int64(window.end.timeIntervalSince1970),
                item.paymentID(month),Int64(due.timeIntervalSince1970)])
    }

    private static func transferMatches(_ db:Database,item:RecurringItem,month:Date,due:Date,
                                        window:DateInterval,period:DateInterval) throws -> [TransactionRecord] {
        guard let from = item.transferFromID, let to = item.transferToID, item.hasTransferPair,
              let day = Calendar.current.dateInterval(of:.day,for:due) else { return [] }
        return try TransactionRecord.fetchAll(db,sql:"""
            SELECT * FROM transactions WHERE ledger_id=? AND is_deleted=0 AND type='transfer'
              AND account_id=? AND target_account_id=? AND amount_cents=?
              AND ((merchant=? AND occurred_at>=? AND occurred_at<?) OR (occurred_at>=? AND occurred_at<?))
              AND duplicate_of IS NULL AND unresolved_transfer=0
              AND (id NOT GLOB 'scheduled_*' OR (occurred_at>=? AND occurred_at<?))
              AND NOT EXISTS (SELECT 1 FROM plan_matches WHERE bill_id=transactions.id AND period_id<>?)
            ORDER BY ABS(occurred_at-?),id
            """,arguments:[item.ledgerID,from,to,item.amountCents,item.name,
                Int64(period.start.timeIntervalSince1970),Int64(period.end.timeIntervalSince1970),
                Int64(window.start.timeIntervalSince1970),Int64(window.end.timeIntervalSince1970),
                Int64(day.start.timeIntervalSince1970),Int64(day.end.timeIntervalSince1970),
                item.paymentID(month),Int64(due.timeIntervalSince1970)])
    }

    func planCandidates(_ item: RecurringItem, month: Date) throws -> [TransactionRecord] {
        try dbPool.read { db in try Self.matches(db, item: item, month: month) }
    }

    // This device's reconciliation never modifies a transaction or its balance.
    func matchPlan(_ item: RecurringItem, month: Date, billID: String?) throws {
        try dbPool.write { db in
            let key = item.paymentID(month)
            guard let billID else {
                try db.execute(sql: "DELETE FROM plan_matches WHERE period_id=?", arguments: [key])
                return
            }
            guard try TransactionRecord.fetchOne(db, key: key) == nil,
                  try Self.matches(db, item: item, month: month).contains(where: { $0.id == billID }) else {
                throw LedgerError("账单已变更，请重新核对。")
            }
            guard try String.fetchOne(db, sql: "SELECT period_id FROM plan_matches WHERE period_id=? OR bill_id=?",
                                      arguments: [key, billID]) == nil else {
                throw LedgerError("这笔账单或本期计划已有关联，请重新核对。")
            }
            try db.execute(sql: "INSERT INTO plan_matches(period_id,bill_id) VALUES (?,?)", arguments: [key,billID])
        }
    }

    private static func resolvePlanPayment(_ db:Database, item:RecurringItem, month:Date) throws
        -> (state:PlanPaymentState, bill:TransactionRecord?) {
        let id = item.paymentID(month)
        if let bill = try TransactionRecord.fetchOne(db,key:id) {
            guard !bill.isDeleted, bill.ledgerId == item.ledgerID else { return (.removed,nil) }
            return (.recorded,bill)
        }
        let linked = try String.fetchOne(db,sql:"SELECT bill_id FROM plan_matches WHERE period_id=?",arguments:[id])
        let candidates = try matches(db,item:item,month:month)
        if let linked {
            guard let bill = candidates.first(where:{ $0.id == linked }) else { return (.outdated,nil) }
            return (.linked,bill)
        }
        return (candidates.isEmpty ? .pending : .similar,nil)
    }

    func paymentStates(_ items: [RecurringItem], in month: Date) throws -> [String: PlanPaymentState] {
        try dbPool.read { db in
            var states: [String: PlanPaymentState] = [:]
            for item in items where item.due(in: month) != nil {
                states[item.id] = try Self.resolvePlanPayment(db,item:item,month:month).state
            }
            return states
        }
    }

    func planBill(_ item:RecurringItem, month:Date) throws -> TransactionRecord? {
        guard item.due(in:month) != nil else { return nil }
        return try dbPool.read { db in
            try Self.resolvePlanPayment(db,item:item,month:month).bill
        }
    }

    private static func validatedPair(_ item:RecurringItem,in db:Database) throws -> (Account,Account) {
        guard item.hasTransferPair, let from = item.transferFromID, let to = item.transferToID,
              let source = try Account.fetchOne(db,key:from), item.accepts(source),
              let target = try Account.fetchOne(db,key:to), item.accepts(target) else {
            throw LedgerError("请选择同一账本内两个不同的可用账户。")
        }
        return (source,target)
    }

    // Revalidate in one write transaction. A sync or manual entry can arrive
    // after the sheet opens or while the app is waking for a scheduled posting.
    func postPlan(_ item:RecurringItem, date:Date, accountID:String, approved:[TransactionRecord] = []) throws -> TransactionRecord {
        let member = currentMemberId, name = currentMemberName
        return try dbPool.write { db in
            let table = item.personal ? "local_plans" : "recurring_items"
            let id = item.paymentID(date)
            guard item.personal || !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
                  let current = try RecurringItem.fetchOne(db,sql:"SELECT * FROM \(table) WHERE id=?",arguments:[item.id]),
                  current.restoredSchedule == item, !current.isDeleted, item.due(in:date) != nil,
                  try TransactionRecord.fetchOne(db,key:id) == nil,
                  try String.fetchOne(db,sql:"SELECT bill_id FROM plan_matches WHERE period_id=?",arguments:[id]) == nil,
                  try Self.matches(db,item:item,month:date) == approved else {
                throw LedgerError("计划或本期账单已变化，请重新核对。")
            }
            var source:Account?
            var target:Account?
            if item.isTransfer {
                guard accountID == item.transferFromID else { throw LedgerError("转出账户已变更，请重新核对。") }
                let pair = try Self.validatedPair(item,in:db)
                source = pair.0
                target = pair.1
            } else if !accountID.isEmpty {
                guard let account = try Account.fetchOne(db,key:accountID), item.accepts(account) else {
                    throw LedgerError("扣款账户已停用或不属于本账本，请重新选择。")
                }
                source = account
            }
            let timestamp = Int64(date.timeIntervalSince1970)
            let record = TransactionRecord(id:id,ledgerId:item.ledgerID,accountId:source?.id,
                targetAccountId:target?.id,type:item.isTransfer ? .transfer : .expense,amountCents:item.amountCents,
                categoryId:item.isTransfer ? "transfer" : item.categoryId,
                merchant:item.name,note:(item.isTransfer ? "固定转账 · " : "固定支出 · ") + item.cycle.displayName,occurredAt:timestamp,
                paidByMemberId:member,paidByName:name,paymentLabel:source?.name ?? "未关联账户",
                fingerprint:"\(timestamp / 60)_\(item.amountCents)_\(BillResolver.normalizeMerchantKey(item.name))",
                isDeleted:false,updatedAt:Int64(Date().timeIntervalSince1970))
            try Self.validateAmounts(record,in:db)
            return try Self.insert(record,in:db,manual:true).record
        }
    }

    func pinnedTransactions(_ ids: [String]) throws -> [TransactionRecord] {
        try dbPool.read { db in
            try ids.prefix(12).compactMap { id -> TransactionRecord? in
                guard let t = try TransactionRecord.fetchOne(db, key: id),
                      !t.isDeleted, t.duplicateOf == nil, !t.unresolvedTransfer,
                      t.type == .expense || t.type == .income else { return nil }
                return t
            }
        }
    }

    func expenses(ledger: String) throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord.fetchAll(db, sql: "SELECT * FROM transactions WHERE ledger_id=? AND type='expense' AND is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0 ORDER BY occurred_at DESC", arguments: [ledger])
        }
    }


    // Include deleted and held bills so a receipt can display undo / restore
    // and exclude unresolved entries without exposing a different ledger.
    func currentReceipt(_ original:[TransactionRecord]) throws -> [TransactionRecord] {
        guard !original.isEmpty else { return [] }
        return try dbPool.read { db in
            let ids = original.map(\.id)
            let rows = try TransactionRecord.filter(ids.contains(Column("id"))).fetchAll(db)
            let index = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
            return original.compactMap { old in
                guard let fresh = index[old.id], fresh.ledgerId == old.ledgerId else { return nil }
                return fresh
            }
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
            if draft.amountCents != tx.amountCents || draft.occurredAt != tx.occurredAt {
                try Self.validateAmounts(draft, in: db)
                tx.amountCents = draft.amountCents
                tx.occurredAt = draft.occurredAt
                tx.detailsRevision = now
            }
            if draft.accountId != tx.accountId || draft.targetAccountId != tx.targetAccountId {
                guard tx.paidByMemberId == currentMemberId else { throw LedgerError("请由原付款人修改付款账户") }
                for id in [draft.accountId, draft.targetAccountId].compactMap({ $0 }) {
                    guard let card = try Account.fetchOne(db, key: id), !card.isDeleted else {
                        throw LedgerError("账户不可用，请重新选择")
                    }
                }
                if tx.requiresAccount, let id = draft.accountId {
                    _ = try Self.reviewAccount(db,id:id,ledger:tx.ledgerId)
                    tx.unresolvedTransfer = false
                }
                if tx.type == .transfer {
                    guard draft.accountId != nil, draft.targetAccountId != nil, draft.accountId != draft.targetAccountId
                    else { throw LedgerError("请选择两个不同的账户") }
                    tx.unresolvedTransfer = false
                    tx.targetAccountId = draft.targetAccountId
                }
                tx.accountId = draft.accountId
                tx.paymentLabel = try draft.accountId.flatMap { try Account.fetchOne(db, key: $0)?.name } ?? "未关联账户"
                tx.detailsRevision = now
            }
            if tx.type == .transfer && draft.feeCents != tx.feeCents {
                guard draft.feeCents >= 0 else { throw LedgerError("手续费不能为负数") }
                tx.feeCents = draft.feeCents
                tx.detailsRevision = now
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
            if original.needsReview { try queueExpenses([tx],in:db) }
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

    private static func reviewAccount(_ db:Database,id:String?,ledger:String) throws -> Account {
        guard let id, let account = try Account.fetchOne(db,key:id), !account.isDeleted,
              !WalletPrefs.archived.contains(id), account.ledgerId == ledger,
              (account.scope == .shared) == (ledger == familyLedgerID) else {
            throw LedgerError("账户已变更，请重新选择同一账本的可用账户")
        }
        return account
    }

    // Resolve both snapshots in one transaction. Never release the second charge
    // or destroy the only payment account if the original changed on another device.
    // The entire comparison is a snapshot. A new sibling, a changed original or
    // a concurrent family decision must invalidate the whole action.
    func keepOriginal(_ original:TransactionRecord, copies:[TransactionRecord], source:String?) throws -> [TransactionRecord] {
        try dbPool.write { db in
            let live = try TransactionRecord.fetchAll(db,sql:"""
                SELECT * FROM transactions WHERE duplicate_of=? AND ledger_id=? AND is_deleted=0 AND needs_review=1
                """,arguments:[original.id,original.ledgerId])
            guard copies.count > 1, copies.count == live.count, Set(live) == Set(copies),
                  !original.isDeleted, original.duplicateOf == nil, original.type != .transfer,
                  original.requiresAccount || !original.needsReview,
                  try TransactionRecord.fetchOne(db,key:original.id) == original,
                  live.allSatisfy({ $0.type == original.type && $0.amountCents == original.amountCents &&
                      $0.paidByMemberId == original.paidByMemberId && $0.separateFrom == nil &&
                      $0.refundOf == nil && $0.updatedAt < Int64.max }) else {
                throw LedgerError("这组账单已变化，请下拉刷新后再核对。")
            }
            var saved = [TransactionRecord]()
            if original.requiresAccount {
                let account = try Self.reviewAccount(db,id:source,ledger:original.ledgerId)
                var kept = original
                guard kept.updatedAt < Int64.max else { throw LedgerError("账单版本异常") }
                kept.accountId = account.id
                kept.paymentLabel = account.name
                kept.unresolvedTransfer = false
                kept.needsReview = false
                kept.updatedAt = max(kept.updatedAt + 1,Int64(Date().timeIntervalSince1970))
                kept.detailsRevision = kept.updatedAt
                try Self.validateAmounts(kept,in:db)
                try kept.update(db)
                saved.append(kept)
            }
            for var row in live {
                try Self.trash(&row,in:db)
                saved.append(row)
            }
            return saved
        }
    }

    func completeOriginal(_ original:TransactionRecord, discarding copy:TransactionRecord,
                          source:String) throws -> [TransactionRecord] {
        try dbPool.write { db in
            guard original.requiresAccount, original.duplicateOf == nil, !original.isDeleted,
                  copy.id != original.id, !copy.isDeleted, copy.needsReview, copy.duplicateOf == original.id,
                  copy.ledgerId == original.ledgerId, copy.type == original.type,
                  copy.paidByMemberId == original.paidByMemberId, copy.amountCents == original.amountCents,
                  try TransactionRecord.fetchOne(db,key:original.id) == original,
                  try TransactionRecord.fetchOne(db,key:copy.id) == copy else {
                throw LedgerError("账单已变化，请刷新后重新核对")
            }
            let account = try Self.reviewAccount(db,id:source,ledger:original.ledgerId)
            var kept = original, removed = copy
            kept.accountId = account.id
            kept.paymentLabel = account.name
            kept.unresolvedTransfer = false
            kept.needsReview = false
            kept.updatedAt = max(kept.updatedAt + 1,Int64(Date().timeIntervalSince1970))
            kept.detailsRevision = kept.updatedAt
            try Self.validateAmounts(kept,in:db)
            try kept.update(db)
            try Self.trash(&removed,in:db)
            return [kept, removed]
        }
    }

    func confirmTransactionReview(id:String, source:String? = nil, target:String? = nil,
                                  expected:TransactionRecord? = nil) throws -> TransactionRecord? {
        let now = Int64(Date().timeIntervalSince1970)
        return try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db,key:id), !tx.isDeleted, tx.needsReview,
                  expected == nil || expected == tx else { throw LedgerError("账单已变化，请刷新后重新核对") }
            if tx.requiresAccount {
                let account = try Self.reviewAccount(db,id:source,ledger:tx.ledgerId)
                tx.accountId = account.id
                tx.paymentLabel = account.name
                tx.unresolvedTransfer = false
                tx.detailsRevision = max(now,tx.updatedAt+1)
            } else if tx.unresolvedTransfer {
                guard let source, let target, source != target else { throw LedgerError("请选择不同的转出、转入账户") }
                let a = try Self.reviewAccount(db,id:source,ledger:tx.ledgerId)
                _ = try Self.reviewAccount(db,id:target,ledger:tx.ledgerId)
                tx.accountId = source
                tx.targetAccountId = target
                tx.paymentLabel = a.name
                tx.unresolvedTransfer = false
            }
            if tx.duplicateOf != nil, let signal = PocketSignal(tx) {
                tx.fingerprint = signal.retained
            }
            if let originalID = tx.duplicateOf { tx.separateFrom = originalID }
            tx.duplicateOf = nil
            tx.needsReview = false
            tx.updatedAt = max(now, tx.updatedAt + 1)
            try tx.update(db)
            try queueExpenses([tx],in:db)
            return tx
        }
    }

    private static func saveLocalPlan(_ item: RecurringItem, in db: Database) throws {
        guard item.personal else { throw LedgerError("个人计划标识无效") }
        try db.execute(sql: """
            INSERT OR REPLACE INTO local_plans
              (id,name,amount_cents,cycle,billing_day,category_id,owner_name,is_deleted,updated_at,first_month,installment_count,
               transfer_from_id,transfer_to_id)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [item.id,item.name,item.amountCents,item.cycle.rawValue,item.billingDay,item.categoryId,
                             item.ownerName,item.isDeleted,item.updatedAt,item.firstMonth,item.installmentCount,
                             item.transferFromID,item.transferToID])
    }

    // Keep period IDs stable when a closed or archived account must be replaced.
    func repairTransfer(_ item:RecurringItem,from:String,to:String) throws {
        try dbPool.write { db in
            let table = item.personal ? "local_plans" : "recurring_items"
            guard item.isTransfer, !item.isDeleted, item.updatedAt < Int64.max,
                  item.personal || !UserDefaults.standard.bool(forKey:"fc15_localOnly"),
                  let current = try RecurringItem.fetchOne(db,sql:"SELECT * FROM \(table) WHERE id=?",arguments:[item.id]),
                  current.restoredSchedule == item else { throw LedgerError("计划已变更，请重新核对。") }
            var updated = item
            updated.transferFromID = from
            updated.transferToID = to
            updated.updatedAt = max(current.updatedAt + 1,Int64(Date().timeIntervalSince1970))
            _ = try Self.validatedPair(updated,in:db)
            if updated.personal { try Self.saveLocalPlan(updated,in:db) }
            else { try updated.update(db) }
        }
    }

    func saveRecurringItem(_ item: RecurringItem, replacing original:RecurringItem? = nil) throws {
        try dbPool.write { db in
            if item.isTransfer { _ = try Self.validatedPair(item,in:db) }
            if let old = original {
                let table = old.personal ? "local_plans" : "recurring_items"
                guard old.personal == item.personal, old.id != item.id,
                      let current = try RecurringItem.fetchOne(db,sql:"SELECT * FROM \(table) WHERE id=?",arguments:[old.id]),
                      current.restoredSchedule == old, !current.isDeleted else {
                    throw LedgerError("计划已变更，请重新打开")
                }
                // A revised window gets its own ID for old sync clients. Retain historical payments and matches.
                try db.execute(sql:"UPDATE \(table) SET is_deleted=1,updated_at=MAX(updated_at+1,?) WHERE id=?",
                               arguments:[item.updatedAt,old.id])
            }
            if item.personal { try Self.saveLocalPlan(item, in: db) }
            else { try item.save(db) }
        }
    }

    func softDeleteRecurringItem(id: String) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM plan_matches WHERE instr(period_id,?)=1", arguments: ["scheduled_\(id)_"])
            if id.hasPrefix("localplan_") {
                try db.execute(sql:"UPDATE local_plans SET is_deleted=1,updated_at=MAX(updated_at+1,?) WHERE id=?", arguments:[now,id])
                return
            }
            guard var item = try RecurringItem.fetchOne(db, key: id) else { return }
            item.isDeleted = true
            item.updatedAt = max(now,item.updatedAt + 1)
            try item.update(db)
        }
    }

    func hasPositionRecord(id:String,removed:Bool) throws -> Bool {
        try dbPool.read { db in try SavingsGoal.fetchOne(db,key:id)?.isDeleted == removed }
    }

    func changeSharedPositions(_ edits:[HoldingEdit], expected:[Holding]? = nil) throws {
        try dbPool.write { db in
            if let expected {
                let rows = try SavingsGoal.filter(Column("is_deleted") == false).fetchAll(db).filter(\.isPosition)
                let items = rows.compactMap { $0.sharedPosition?.item }
                guard rows.count == items.count, items.count == expected.count, items.allSatisfy({ expected.contains($0) }) else {
                    throw LedgerError("家庭持仓有更新，请重新识别后核对")
                }
            }
            for edit in edits {
                let key = LedgerHolding(item:edit.item,shared:true).id
                let current = try SavingsGoal.fetchOne(db,key:key)
                guard (current == nil) == (edit.original == nil) else {
                    throw LedgerError("家人已修改或移除这笔持仓，请重新打开")
                }
                let item = try edit.resolve(current:current?.sharedPosition?.item)
                let stamp = Int64(Date().timeIntervalSince1970 * 1000)
                let prior = current?.updatedAt ?? 0
                guard prior < Int64.max else { throw LedgerError("持仓时间异常") }
                let row = try SavingsGoal.positionRow(item,removed:edit.remove,revision:max(stamp,prior + 1))
                try row.save(db)
            }
        }
    }

    func saveSavingsGoal(_ goal: SavingsGoal) throws {
        try dbPool.write { db in
            try goal.save(db)
        }
    }

    func setGoalTracking(id:String, enabled:Bool) throws {
        try dbPool.write { db in
            guard var goal = try SavingsGoal.fetchOne(db,key:id), !goal.isLocalGoal else {
                throw LedgerError("存钱目标已变更，请重新打开")
            }
            try goal.setTracking(enabled,now:Int64(Date().timeIntervalSince1970))
            try goal.update(db)
        }
    }

    func contributeToSavingsGoal(id: String, deltaCents: Int) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var goal = try SavingsGoal.fetchOne(db, key: id), !goal.isDeleted, !goal.isPosition,
                  deltaCents > 0, goal.currentCents <= Int.max - deltaCents, goal.updatedAt < Int64.max else {
                throw LedgerError("目标已失效或金额无效")
            }
            guard !goal.followsNetAssets else { throw LedgerError("已存金额已跟随家庭净资产，无需手动存入") }
            try goal.addDeposit(deltaCents, member: currentMemberId, name: currentMemberName)
            goal.updatedAt = max(now, goal.updatedAt + 1)
            try goal.update(db)
        }
    }

    func softDeleteSavingsGoal(id: String) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try dbPool.write { db in
            guard var goal = try SavingsGoal.fetchOne(db, key: id), goal.updatedAt < Int64.max else { return }
            goal.isDeleted = true
            goal.updatedAt = max(now,goal.updatedAt + 1)
            try goal.update(db)
        }
    }

    func softDeleteTransaction(id:String, keeping original:TransactionRecord? = nil,
                               expected:TransactionRecord? = nil) throws -> TransactionRecord? {
        try dbPool.write { db in
            guard var tx = try TransactionRecord.fetchOne(db,key:id), !tx.isDeleted else { return nil }
            if let original {
                guard tx == expected, tx.needsReview, tx.duplicateOf == original.id, tx.id != original.id,
                      tx.ledgerId == original.ledgerId, !original.isDeleted, original.duplicateOf == nil,
                      try TransactionRecord.fetchOne(db,key:original.id) == original else {
                    throw LedgerError("原单已变化，两笔均未改动，请刷新后再核对")
                }
            }
            try Self.trash(&tx, in: db)
            return tx
        }
    }

    func restoreTransaction(id: String) throws -> TransactionRecord? {
        try restoreTransactions(ids: [id]).first
    }

    func calibrate(_ expected: AccountBalanceSummary, to target: Int) throws {
        try dbPool.write { db in
            guard var card = try Account.fetchOne(db, key: expected.id), card == expected.account, !card.isDeleted else {
                throw LedgerError("账户已变动，请重新核对余额")
            }
            let delta = try Int.fetchOne(db, sql: """
                SELECT COALESCE(SUM(CASE WHEN account_id=? THEN
                    CASE WHEN type IN ('expense','transfer') THEN -amount_cents-fee_cents ELSE amount_cents END
                    ELSE 0 END + CASE WHEN type='transfer' AND target_account_id=? THEN amount_cents ELSE 0 END),0)
                FROM transactions WHERE is_deleted=0 AND duplicate_of IS NULL AND unresolved_transfer=0
                """, arguments: [card.id, card.id]) ?? 0
            guard expected.currentBalanceCents == card.initialBalanceCents + delta else {
                throw LedgerError("有新流水，请重新核对余额")
            }
            card.initialBalanceCents = target - delta
            card.updatedAt = max(card.updatedAt + 1, Int64(Date().timeIntervalSince1970))
            try card.update(db)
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
                if incoming.isDeleted && !local.isDeleted {
                    // A deletion takes priority over a concurrent edit.
                } else if !incoming.isDeleted && !local.isDeleted && incoming.id.hasPrefix(PocketWire.billPrefix),
                          let incomingID = incoming.pocketCheckerID, let localID = local.pocketCheckerID,
                          (incoming.pocketCheckedAt != local.pocketCheckedAt || incomingID != localID) {
                    // Concurrent confirmations share a bill ID. Resolve timestamp ties
                    // consistently, then advance the winning revision for older servers.
                    let remoteKey = (incoming.pocketCheckedAt ?? 0,incomingID)
                    let localKey = (local.pocketCheckedAt ?? 0,localID)
                    if localKey > remoteKey { updated = local }
                    if updated.updatedAt < Int64.max { updated.updatedAt += 1 }
                } else if !local.isDeleted && !incoming.isDeleted && incoming.separateFrom != nil &&
                            local.separateFrom == nil && incoming.duplicateOf == nil {
                    // Concurrent explicit approval wins over automatic suppression.
                    if updated.updatedAt < Int64.max { updated.updatedAt += 1 }
                } else { return false }
            } else if local.updatedAt > incoming.updatedAt { return false }
            if updated.separateFrom == nil && !updated.isDeleted {
                updated.separateFrom = local.separateFrom
                if updated.separateFrom != nil, updated.duplicateOf != nil {
                    updated.duplicateOf = nil
                    updated.needsReview = updated.unresolvedTransfer
                }
            }
            if let direction = local.pocketIncoming { updated.pocketIncoming = direction }
            if updated.pocketCheckerID == nil && !updated.isDeleted {
                updated.pocketCheckerID = local.pocketCheckerID
                updated.pocketCheckedBy = local.pocketCheckedBy
                updated.pocketCheckedAt = local.pocketCheckedAt
            }
            if incoming.isDeleted {
                updated = local
                updated.isDeleted = true
                updated.updatedAt = incoming.updatedAt
            } else if local.paidByMemberId == currentMemberId && !incoming.id.hasPrefix(PocketWire.billPrefix) {
                if incoming.accountId == nil && !local.unresolvedTransfer && incoming.paymentLabel != "未关联账户" {
                    updated.accountId = local.accountId
                    updated.paymentLabel = local.paymentLabel
                }
                if incoming.targetAccountId == nil && !local.unresolvedTransfer { updated.targetAccountId = local.targetAccountId }
            }
        }
        if updated.isBankNotice && updated.sharedFingerprint != updated.fingerprint {
            updated.fingerprint = updated.sharedFingerprint
            if updated.updatedAt < Int64.max { updated.updatedAt += 1 }
        }
        try updated.save(db)
        if !updated.isDeleted, updated.type == .expense || updated.type == .transfer, updated.duplicateOf == nil,
           let preferred = PaymentOrder.sharedID(updated.fingerprint),
           try Int.fetchOne(db,sql:"SELECT 1 FROM transactions WHERE ledger_id=? AND fingerprint=? AND id<>? AND is_deleted=0 AND duplicate_of IS NULL LIMIT 1",
                            arguments:[Self.familyLedgerID,updated.fingerprint,updated.id]) != nil {
            // Earlier CSV imports used random IDs. Reconcile only this arriving order.
            // Keep the original rows available for review and preserve linked refunds.
            let copies = try TransactionRecord.fetchAll(db,sql:"""
                SELECT * FROM transactions WHERE ledger_id=? AND fingerprint=? AND type IN ('expense','transfer')
                AND is_deleted=0 AND duplicate_of IS NULL
                ORDER BY EXISTS(SELECT 1 FROM transactions r WHERE r.refund_of=transactions.id AND r.is_deleted=0) DESC,
                         type='expense' DESC, id=? DESC, id
                """,arguments:[Self.familyLedgerID,updated.fingerprint,preferred])
            if copies.count > 1, let keeper = copies.first {
                for var copy in copies.dropFirst() {
                    guard try Int.fetchOne(db,sql:"SELECT 1 FROM transactions WHERE refund_of=? AND is_deleted=0 LIMIT 1",arguments:[copy.id]) == nil else { continue }
                    copy.duplicateOf = keeper.id
                    copy.needsReview = true
                    copy.updatedAt = max(keeper.updatedAt,copy.updatedAt) + 1
                    try copy.update(db)
                }
            }
        }
        return true
    }

    // Compare once after merging a packet, independent of arrival order. Use
    // the existing duplicate queue so a second push never adds to balances
    // until a family member explicitly chooses to keep both.
    private static func reviewIndependentNotices(_ db:Database) throws -> Int {
        let rows = try TransactionRecord.fetchAll(db,sql:"""
            SELECT * FROM transactions WHERE ledger_id=? AND id GLOB 'fcposted_*'
              AND fingerprint GLOB 'pocket-notice:*' AND duplicate_of IS NULL
              AND is_deleted=0 AND unresolved_transfer=0
            """,arguments:[familyLedgerID])
        let candidates = rows.compactMap { row -> (PocketSignal,TransactionRecord)? in
            guard let signal = PocketSignal(row) else { return nil }
            return (signal,row)
        }.sorted { ($0.0.time,$0.1.id) < ($1.0.time,$1.1.id) }
        var first = [String:(PocketSignal,TransactionRecord)]()
        var count = 0
        for (signal,row) in candidates {
            guard let (earlier,original) = first[signal.group], signal.near(earlier),
                  original.amountCents == row.amountCents else {
                first[signal.group] = (signal,row)
                continue
            }
            guard row.updatedAt < Int64.max,
                  try Int.fetchOne(db,sql:"SELECT 1 FROM transactions WHERE refund_of=? AND is_deleted=0 LIMIT 1",
                                   arguments:[row.id]) == nil else { continue }
            var held = row
            held.duplicateOf = original.id
            held.needsReview = true
            held.updatedAt += 1
            try held.update(db)
            count += 1
        }
        return count
    }

    private static func isReviewAnchor(_ db:Database,_ tx:TransactionRecord) throws -> Bool {
        if tx.separateFrom != nil { return true }
        return try Int.fetchOne(db,sql:"SELECT 1 FROM transactions WHERE (refund_of=? OR duplicate_of=?) AND is_deleted=0 LIMIT 1",
                                arguments:[tx.id,tx.id]) != nil
    }

    // Only inspect changed family captures and their indexed ten-minute windows.
    // Decide after the whole packet has arrived, independent of which device sent it.
    private static func reviewSyncedCaptures(_ db:Database, ids:Set<String>) throws -> Int {
        var held = 0
        for id in ids.sorted() {
            guard let bill = try TransactionRecord.fetchOne(db,key:id),
                  bill.ledgerId == familyLedgerID, bill.isSyncCapture else { continue }
            let nearby = try nearbyBills(db,bill)
            for other in nearby where other.isSyncCapture && other.captureChannel != bill.captureChannel {
                guard other.separateFrom != bill.id, bill.separateFrom != other.id,
                      bill.possibleCopy(of:other) else { continue }
                // Prefer an existing original to prevent chains when a third channel
                // arrives. An explicit keep-both decision or linked refund also wins.
                let fixedBill = try isReviewAnchor(db,bill)
                let fixedOther = try isReviewAnchor(db,other)
                guard !fixedBill || !fixedOther else { continue }
                let keepBill = fixedBill || (!fixedOther && bill.reviewPriority < other.reviewPriority)
                let original = keepBill ? bill : other
                var copy = keepBill ? other : bill
                guard copy.updatedAt < Int64.max else { continue }
                copy.duplicateOf = original.id
                copy.needsReview = true
                copy.updatedAt += 1
                try copy.update(db)
                held += 1
                if !keepBill { break }
            }
        }
        return held
    }

    // Two devices may each have chosen a different original before seeing the
    // other's packet. Include already-held rows, even if no visible bill arrived.
    // Follow only explicit duplicate links, never cluster by amount alone.
    private static func normalizeCaptureLinks(_ db:Database) throws -> Int {
        let rows = try TransactionRecord.fetchAll(db,sql:"""
            WITH linked AS (
                SELECT id, duplicate_of FROM transactions
                WHERE ledger_id=? AND duplicate_of IS NOT NULL AND is_deleted=0
            )
            SELECT * FROM transactions
            WHERE id IN (SELECT id FROM linked UNION SELECT duplicate_of FROM linked)
              AND ledger_id=? AND is_deleted=0
            """,arguments:[familyLedgerID,familyLedgerID])
        guard !rows.isEmpty else { return 0 }
        let bills = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
        var links = [String:[String]]()
        for bill in rows {
            guard let id = bill.duplicateOf, let other = bills[id], bill.needsReview,
                  bill.captureChannel != nil, other.captureChannel != nil,
                  bill.type != .transfer, bill.type == other.type, bill.amountCents == other.amountCents,
                  bill.refundOf == nil, other.refundOf == nil,
                  !bill.paidByMemberId.isEmpty, bill.paidByMemberId == other.paidByMemberId else { continue }
            links[bill.id,default:[]].append(id)
            links[id,default:[]].append(bill.id)
        }
        var seen = Set<String>(), changed = 0
        for key in links.keys where !seen.contains(key) {
            var stack = [key], group = [TransactionRecord]()
            while let id = stack.popLast() {
                guard seen.insert(id).inserted, let item = bills[id] else { continue }
                group.append(item)
                stack.append(contentsOf:links[id] ?? [])
            }
            let ids = Set(group.map(\.id))
            guard group.allSatisfy({ $0.duplicateOf.map { ids.contains($0) } ?? true }),
                  Set(group.compactMap(\.captureChannel)).count > 1 else { continue }
            // Explicit keep-both decisions and expenses with refunds cannot be demoted.
            var protected = Set(group.filter { $0.separateFrom != nil }.map(\.id))
            for item in group {
                if let accepted = item.separateFrom, ids.contains(accepted) { protected.insert(accepted) }
                if try Int.fetchOne(db,sql:"SELECT 1 FROM transactions WHERE refund_of=? AND is_deleted=0 LIMIT 1",
                                    arguments:[item.id]) != nil { protected.insert(item.id) }
            }
            let ranked = group.sorted { $0.reviewPriority < $1.reviewPriority }
            guard let root = ranked.first(where:{ protected.contains($0.id) }) ?? ranked.first else { continue }
            for var item in group {
                let parent:String? = item.id == root.id || protected.contains(item.id) ? nil : root.id
                guard item.duplicateOf != parent, item.updatedAt < Int64.max else { continue }
                item.duplicateOf = parent
                item.needsReview = parent != nil || item.unresolvedTransfer
                item.updatedAt += 1
                try item.update(db)
                changed += 1
            }
        }
        return changed
    }

    func upsertRemoteRecord(_ tx: TransactionRecord) throws {
        try dbPool.write { db in
            guard try mergeTransaction(tx, db:db) else { return }
            if PocketSignal(tx) != nil { _ = try Self.reviewIndependentNotices(db) }
            if tx.isSyncCapture { _ = try Self.reviewSyncedCaptures(db,ids:[tx.id]) }
            if tx.captureChannel != nil || tx.refundOf != nil || tx.isDeleted {
                _ = try Self.normalizeCaptureLinks(db)
            }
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
        result.fingerprint = tx.sharedFingerprint
        if !shared.contains(tx.accountId ?? "") {
            result.accountId = nil
            result.paymentLabel = tx.accountId == nil && tx.paymentLabel == "未关联账户" ? "未关联账户" : "个人支付"
        }
        if !shared.contains(tx.targetAccountId ?? "") { result.targetAccountId = nil }
        return result
    }
    func makeSanitizedFamilySyncPacket() throws -> FamilySyncPacket {
        try dbPool.read { db in
            let allAccounts = try Account.fetchAll(db)

            let sharedAccounts = allAccounts.filter { $0.scope == .shared }
            let sharedIDs = Set(sharedAccounts.map { $0.id })
            var familyTxs = try TransactionRecord
                .filter(Column("ledger_id") == Self.familyLedgerID || Column("moved_out_of_family_at") != nil)
                .fetchAll(db)
                .map { Self.outbound($0, shared: sharedIDs) }
            if !UserDefaults.standard.bool(forKey:"fc15_localOnly") {
                let notices = try PocketNotice.fetchAll(db)
                familyTxs += notices.map { PocketWire.message($0.id,notice:$0) }
                let closed = try String.fetchAll(db,sql:"SELECT id FROM pocket_closed")
                familyTxs += closed.map { PocketWire.message($0) }
            }
            let familyLedger = try Ledger.fetchOne(db, key: Self.familyLedgerID)
            let recurring = try RecurringItem.fetchAll(db).compactMap { $0.forFamilySync(shared:sharedIDs) }
            let goals = try SavingsGoal.fetchAll(db)
            return FamilySyncPacket(
                senderMemberId: currentMemberId,
                senderName: currentMemberName,
                sharedAccounts: sharedAccounts,
                familyTransactions: familyTxs,
                familyBudgetCents: familyLedger?.monthlyBudgetCents ?? 0,
                familyBudgetUpdatedAt: familyLedger?.updatedAt ?? 1,
                recurringItems: recurring,
                savingsGoals: goals,
                sharedShortcutURL: UserDefaults.standard.string(forKey: "shortcut_icloud_link")
            )
        }
    }

    // Persist in the same transaction as the bill. A replay cannot replace
    // the delivered state. Nothing in this table is included in family sync.
    private func queueExpenses(_ rows:[TransactionRecord],in db:Database) throws {
        guard FamilyExpenseAlerts.enabled || !sendsAlerts else { return }
        for row in rows where FamilyExpenseAlerts.qualifies(row) {
            try db.execute(sql:"INSERT OR IGNORE INTO expense_alerts(bill) VALUES (?)",arguments:[row.id])
        }
    }

    func pendingExpenseAlerts() throws -> [String] {
        try dbPool.read { db in
            try String.fetchAll(db,sql:"SELECT bill FROM expense_alerts WHERE delivered=0 ORDER BY rowid")
        }
    }

    func acknowledgeExpense(_ id:String) throws {
        try dbPool.write { db in
            try db.execute(sql:"UPDATE expense_alerts SET delivered=1 WHERE bill=?",arguments:[id])
        }
    }

    func dismissPendingExpenses() throws {
        try dbPool.write { db in
            try db.execute(sql:"UPDATE expense_alerts SET delivered=1 WHERE delivered=0")
        }
    }

    func notifyFamilyExpenses(_ rows:[TransactionRecord]) {
        guard sendsAlerts, FamilyExpenseAlerts.enabled, rows.contains(where:FamilyExpenseAlerts.qualifies) else { return }
        // Also covers a pending SMS being resolved through the regular bill editor.
        try? dbPool.write { db in try queueExpenses(rows,in:db) }
        FamilyExpenseAlerts.resume()
    }

    func applyFamilySyncPacket(_ packet: FamilySyncPacket) throws -> Int {
        var merged = 0
        var notify = false
        var message = false
        let owner = currentMemberId
        let configured = UserDefaults.standard.integer(forKey: "fc_alert_amount")
        let threshold = (configured > 0 ? min(configured,100000) : 1000) * 100
        let now = Int64(Date().timeIntervalSince1970)
        let enabled = AutoNotifyPreference.isEnabled
        let perExpense = FamilyExpenseAlerts.enabled || !sendsAlerts
        let since = sendsAlerts ? FamilyExpenseAlerts.since : 1
        var expenses = [TransactionRecord]()
        try dbPool.write { db in
            if !UserDefaults.standard.bool(forKey:"fc15_localOnly") {
                merged += try Self.applyInbox(packet.familyTransactions,db:db)
            }
            for acc in packet.sharedAccounts where acc.scope == .shared {
                if let local = try Account.fetchOne(db, key: acc.id), local.updatedAt >= acc.updatedAt {
                    continue
                }
                try acc.save(db)
                merged += 1
            }

            var checkNotices = false
            var captures = Set<String>()
            for tx in packet.familyTransactions where tx.ledgerId == Self.familyLedgerID {
                let expense = perExpense && FamilyExpenseAlerts.qualifies(tx)
                let qualifies = !expense && enabled && !notify && !tx.isDeleted && !tx.needsReview &&
                    tx.type == .expense && tx.amountCents >= threshold && tx.paidByMemberId != owner &&
                    tx.occurredAt >= now - 86400 && tx.occurredAt <= now && tx.duplicateOf == nil
                let previous = (expense || qualifies) ? try TransactionRecord.fetchOne(db,key:tx.id) : nil
                let fresh = qualifies && previous == nil
                let hasComment = !tx.isDeleted && !tx.partnerComment.isEmpty && tx.ackRevision >= now - 86400 && tx.paidByMemberId == owner && tx.partnerAckBy != currentMemberName
                let oldAck = hasComment ? try TransactionRecord.fetchOne(db,key:tx.id)?.ackRevision : nil
                if try mergeTransaction(tx, db: db) {
                    if tx.isSyncCapture { captures.insert(tx.id) }
                    if PocketSignal(tx) != nil { checkNotices = true }
                    if hasComment && (oldAck ?? 0) < tx.ackRevision { message = true }
                    merged += 1
                    if fresh { notify = true }
                    if expense && (previous?.needsReview == true ||
                        (previous?.type == .transfer && previous?.isDeleted == false) ||
                        (previous == nil && since > 0 &&
                        FamilyExpenseAlerts.recent(tx,since:since,now:now))) { expenses.append(tx) }
                }
            }

            if checkNotices { merged += try Self.reviewIndependentNotices(db) }
            merged += try Self.reviewSyncedCaptures(db,ids:captures)
            if merged > 0 { merged += try Self.normalizeCaptureLinks(db) }

            // Only rows still counted after duplicate reconciliation are eligible.
            expenses = try expenses.compactMap { try TransactionRecord.fetchOne(db,key:$0.id) }
                .filter(FamilyExpenseAlerts.qualifies)
            try queueExpenses(expenses,in:db)

            let remoteBudgetTs = packet.familyBudgetUpdatedAt ?? Int64(Date().timeIntervalSince1970)
            if var family = try Ledger.fetchOne(db, key: Self.familyLedgerID),
               remoteBudgetTs > family.updatedAt,
               family.monthlyBudgetCents != packet.familyBudgetCents {
                family.monthlyBudgetCents = packet.familyBudgetCents
                family.updatedAt = remoteBudgetTs
                try family.update(db)
                merged += 1
            }

            for wire in packet.recurringItems ?? [] {
                guard let item = wire.fromFamilySync else { continue }
                if let local = try RecurringItem.fetchOne(db, key: item.id), local.updatedAt >= item.updatedAt {
                    continue
                }
                try item.save(db)
                merged += 1
            }

            for remote in packet.savingsGoals ?? [] {
                var goal = remote
                if let local = try SavingsGoal.fetchOne(db, key: remote.id) {
                    goal = try local.merging(remote)
                    if goal == local { continue }
                }
                try goal.save(db)
                merged += 1
            }
        }
        let incoming = packet.familyTransactions.filter { $0.ledgerId == Self.familyLedgerID && !$0.isDeleted }.map(\.categoryId)
        CategoryCatalog.include(incoming + (packet.recurringItems ?? []).filter { !$0.isDeleted && !$0.personal }.map(\.categoryId))
        if sendsAlerts && !expenses.isEmpty { FamilyExpenseAlerts.resume() }
        if notify { AutoNotifyPreference.postFamilyAlert() }
        if message { AutoNotifyPreference.postComment() }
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
                personalPlans: try RecurringItem.fetchAll(db, sql: "SELECT * FROM local_plans"),
                savingsGoals: try SavingsGoal.fetchAll(db),
                customCategoryIDs: CategoryCatalog.ids,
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
            _ = try Self.normalizeCaptureLinks(db)
            for rule in archive.merchantRules {
                if let local = try MerchantRule.fetchOne(db, key: rule.merchantKey), local.updatedAt > rule.updatedAt {
                    continue
                }
                try rule.save(db)
            }
            for item in archive.personalPlans ?? [] where item.personal {
                if let stamp = try Int64.fetchOne(db, sql:"SELECT updated_at FROM local_plans WHERE id=?",arguments:[item.id]),
                   stamp > item.updatedAt { continue }
                try Self.saveLocalPlan(item, in: db)
            }
            for item in archive.recurringItems ?? [] where !item.personal {
                if let local = try RecurringItem.fetchOne(db, key: item.id), local.updatedAt > item.updatedAt {
                    continue
                }
                try item.restoredSchedule.save(db)
            }
            for goal in archive.savingsGoals ?? [] {
                if let local = try SavingsGoal.fetchOne(db, key: goal.id), local.updatedAt > goal.updatedAt {
                    continue
                }
                try goal.save(db)
            }
        }

        CategoryCatalog.include((archive.customCategoryIDs ?? []) + archive.transactions.map(\.categoryId))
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


enum BatchChange {
    case delete, category(String), move(String)
}

struct BillEvent: FetchableRecord, Decodable, Identifiable {
    let seq: Int64
    let stamp: Int64
    let fields: String
    var id: Int64 { seq }
}

extension DatabaseManager {
    private static func validateAmounts(_ tx: TransactionRecord, in db: Database) throws {
        guard tx.amountCents > 0, tx.amountCents < 1_000_000_000_000 else { throw LedgerError("请输入有效的正数金额") }
        if let key = tx.refundOf {
            guard let parent = try TransactionRecord.fetchOne(db, key: key), !parent.isDeleted,
                  parent.type == .expense, parent.ledgerId == tx.ledgerId,
                  parent.occurredAt <= tx.occurredAt else { throw LedgerError("请先恢复原消费，退款日期不得早于消费") }
            let paid = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(amount_cents),0) FROM transactions WHERE refund_of=? AND id<>? AND is_deleted=0 AND duplicate_of IS NULL", arguments: [key,tx.id]) ?? 0
            if tx.amountCents > parent.amountCents - paid { throw LedgerError("累计退款超过原消费") }
        } else if tx.type == .expense {
            let refunds = try TransactionRecord.fetchAll(db, sql: "SELECT * FROM transactions WHERE refund_of=? AND is_deleted=0 AND duplicate_of IS NULL", arguments: [tx.id])
            guard refunds.reduce(0, { $0 + $1.amountCents }) <= tx.amountCents,
                  refunds.allSatisfy({ $0.occurredAt >= tx.occurredAt && $0.ledgerId == tx.ledgerId })
            else { throw LedgerError("消费金额不能少于已退款金额，时间不能晚于退款") }
        }
    }

    private static func trash(_ tx: inout TransactionRecord, in db: Database) throws {
        if try Int.fetchOne(db, sql: "SELECT 1 FROM transactions WHERE refund_of=? AND is_deleted=0 LIMIT 1", arguments: [tx.id]) != nil {
            throw LedgerError("请先处理关联退款，或同时选择原单与退款")
        }
        let now = Int64(Date().timeIntervalSince1970)
        tx.isDeleted = true
        tx.updatedAt = max(now, tx.updatedAt + 1)
        try tx.update(db)
        try db.execute(sql: "INSERT OR REPLACE INTO recent_deletions(bill,deleted_at) VALUES(?,?)", arguments: [tx.id,now])
    }

    func recentDeletions() throws -> [TransactionRecord] {
        try dbPool.read { db in
            try TransactionRecord.fetchAll(db, sql: """
                SELECT t.* FROM transactions t JOIN recent_deletions r ON r.bill=t.id
                WHERE t.is_deleted=1 AND t.amount_cents>0 AND r.deleted_at>=?
                ORDER BY r.deleted_at DESC, t.occurred_at
                """, arguments: [Int64(Date().timeIntervalSince1970) - 30 * 86400])
        }
    }

    func restoreTransactions(ids: [String]) throws -> [TransactionRecord] {
        try dbPool.write { db in
            let now = Int64(Date().timeIntervalSince1970)
            let rows = try Set(ids).map { id -> TransactionRecord in
                guard let tx = try TransactionRecord.fetchOne(db, key: id), tx.isDeleted, tx.amountCents > 0,
                      try Int.fetchOne(db, sql: "SELECT 1 FROM recent_deletions WHERE bill=? AND deleted_at>=?", arguments: [id, now - 30 * 86400]) != nil
                else { throw LedgerError("账单已恢复或超出 30 天恢复期") }
                return tx
            }
            return try rows.sorted { $0.refundOf == nil && $1.refundOf != nil }.map { original in
                var tx = original
                try Self.validateAmounts(tx, in: db)
                if let id = tx.refundOf, let parent = try TransactionRecord.fetchOne(db, key: id) { tx.categoryId = parent.categoryId }
                tx.isDeleted = false
                tx.updatedAt = max(now, tx.updatedAt + 1)
                try tx.update(db)
                return tx
            }
        }
    }

    func applyBatch(_ rows: [TransactionRecord], change: BatchChange) throws -> [TransactionRecord] {
        try dbPool.write { db in
            guard !rows.isEmpty else { throw LedgerError("请先选择账单") }
            for row in rows {
                guard let latest = try TransactionRecord.fetchOne(db, key: row.id), latest == row, !latest.isDeleted else {
                    throw LedgerError("账单有变动，请重新选择")
                }
            }
            let now = Int64(Date().timeIntervalSince1970)
            var updated: [TransactionRecord] = []
            for original in rows.sorted(by: { $0.refundOf != nil && $1.refundOf == nil }) {
                var tx = original
                switch change {
                case .delete:
                    try Self.trash(&tx, in: db)
                case .move(let ledger):
                    if tx.ledgerId == ledger { continue }
                    try Self.checkLedgerChange(tx, in: db)
                    tx.ledgerId = ledger
                    tx.updatedAt = max(now, tx.updatedAt + 1)
                    tx.movedOutOfFamilyAt = tx.ledgerId == Self.familyLedgerID ? nil : tx.updatedAt
                    try tx.update(db)
                case .category(let category):
                    guard tx.refundOf == nil, tx.type != .transfer,
                          BillCategory.find(category).type == (tx.type == .refund ? .expense : tx.type)
                    else { throw LedgerError("请选择同类型账单，关联退款的分类跟随原消费") }
                    tx.categoryId = category
                    tx.updatedAt = max(now,tx.updatedAt + 1)
                    tx.categoryRevision = tx.updatedAt
                    try tx.update(db)
                    try Self.updateLinkedRefunds(for: tx, in: db)
                }
                updated.append(tx)
            }
            return updated
        }
    }

    func events(for id: String) throws -> [BillEvent] {
        try dbPool.read { db in
            try BillEvent.fetchAll(db, sql: "SELECT * FROM bill_events WHERE bill=? ORDER BY seq DESC", arguments: [id])
        }
    }

    func markDelivered(_ packet: FamilySyncPacket) throws {
        try dbPool.write { db in
            for bill in packet.familyTransactions {
                if PocketWire.identifier(bill) != nil {
                    guard bill.updatedAt == 2 || PocketWire.pending(bill) != nil else { continue }
                    // Closed (2) is terminal. A delayed acknowledgement of pending
                    // (1) must never make this notification pending again.
                    try db.execute(sql:"""
                        INSERT INTO nas_receipts VALUES(?,?,1) ON CONFLICT(bill) DO UPDATE
                        SET stamp=excluded.stamp WHERE stamp < excluded.stamp
                        """,arguments:[bill.id,bill.updatedAt])
                    continue
                }
                guard bill.ledgerId == Self.familyLedgerID else { continue }
                try db.execute(sql: """
                    INSERT INTO nas_receipts VALUES(?,?,?) ON CONFLICT(bill) DO UPDATE
                    SET stamp=excluded.stamp, deleted=excluded.deleted
                    WHERE stamp!=excluded.stamp OR deleted!=excluded.deleted
                    """, arguments: [bill.id,bill.updatedAt,bill.isDeleted])
            }
        }
    }

    func pendingNASCount() throws -> Int {
        try dbPool.read { db in
            let bills = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM transactions t LEFT JOIN nas_receipts r ON r.bill=t.id
                WHERE (t.ledger_id=? OR t.moved_out_of_family_at IS NOT NULL)
                AND (r.bill IS NULL OR r.stamp!=COALESCE(t.moved_out_of_family_at,t.updated_at)
                OR r.deleted!=(t.is_deleted OR t.moved_out_of_family_at IS NOT NULL))
                """, arguments: [Self.familyLedgerID]) ?? 0
            guard !UserDefaults.standard.bool(forKey:"fc15_localOnly") else { return bills }
            let notices = try Int.fetchOne(db,sql:"""
                SELECT COUNT(*) FROM (
                    SELECT id,1 AS revision FROM pocket_notices
                    UNION ALL SELECT id,2 FROM pocket_closed
                ) n LEFT JOIN nas_receipts r ON r.bill=? || n.id
                WHERE r.bill IS NULL OR r.stamp<n.revision
                """,arguments:[PocketWire.prefix]) ?? 0
            return bills + notices
        }
    }
}
