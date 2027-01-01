import CloudKit
import Foundation

/// Manages iOS 17+ CKSyncEngine + CKShare for the shared Family Ledger zone.
/// Active when built with ENABLE_CLOUDKIT (paid Apple Developer Program).
actor CloudKitSyncManager {
    static let shared = CloudKitSyncManager()
    static let containerID = "iCloud.com.familycost.app"
    static let familyZoneName = "FamilyLedgerZone"

    private var container: CKContainer?
    private var privateDB: CKDatabase?
    private var sharedDB: CKDatabase?
    private var syncEngine: CKSyncEngine?
    private var sharedSyncEngine: CKSyncEngine?
    private var stateSerializationURL: URL
    private var sharedStateSerializationURL: URL

    private init() {
        let dir = DatabaseManager.groupContainer
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        stateSerializationURL = dir.appendingPathComponent("ck_sync_state.bin")
        sharedStateSerializationURL = dir.appendingPathComponent("ck_shared_sync_state.bin")
    }

    func start() async {
        #if ENABLE_CLOUDKIT
        guard syncEngine == nil else { return }
        let ckContainer = CKContainer(identifier: Self.containerID)
        let privDB = ckContainer.privateCloudDatabase
        let shDB = ckContainer.sharedCloudDatabase
        container = ckContainer
        privateDB = privDB
        sharedDB = shDB

        let savedState = loadStateSerialization(from: stateSerializationURL)
        let config = CKSyncEngine.Configuration(
            database: privDB,
            stateSerialization: savedState,
            delegate: SyncEngineDelegateBridge.shared
        )
        let engine = CKSyncEngine(config)
        syncEngine = engine
        ensureFamilyZoneScheduled(engine: engine)

        let sharedSavedState = loadStateSerialization(from: sharedStateSerializationURL)
        let sharedConfig = CKSyncEngine.Configuration(
            database: shDB,
            stateSerialization: sharedSavedState,
            delegate: SyncEngineDelegateBridge.shared
        )
        sharedSyncEngine = CKSyncEngine(sharedConfig)
        #endif
    }

    func enqueueTransactionUpload(_ tx: TransactionRecord) async {
        #if ENABLE_CLOUDKIT
        if syncEngine == nil {
            await start()
        }
        guard let engine = syncEngine else { return }
        let zoneID = CKRecordZone.ID(zoneName: Self.familyZoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: "tx_\(tx.id)", zoneID: zoneID)

        if tx.ledgerId == DatabaseManager.familyLedgerID || tx.movedOutOfFamilyAt != nil {
            engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        } else {
            engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        }
        #endif
    }

    func createOrFetchFamilyShare() async throws -> CKShare {
        #if ENABLE_CLOUDKIT
        if privateDB == nil { await start() }
        guard let privateDB else {
            throw NSError(domain: "FamilyCost.CloudKit", code: -2)
        }
        let zoneID = CKRecordZone.ID(zoneName: Self.familyZoneName, ownerName: CKCurrentUserDefaultName)
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)

        if let existing = try? await privateDB.record(for: shareID) as? CKShare {
            return existing
        }

        let zone = CKRecordZone(zoneID: zoneID)
        _ = try await privateDB.save(zone)

        let share = CKShare(recordZoneID: zoneID)
        share[CKShare.SystemFieldKey.title] = "我们的家庭共同账本"
        share.publicPermission = .none
        let saved = try await privateDB.save(share)
        guard let savedShare = saved as? CKShare else {
            throw NSError(domain: "FamilyCost.CloudKit", code: -1)
        }
        return savedShare
        #else
        throw NSError(domain: "FamilyCost.CloudKit", code: -3, userInfo: [
            NSLocalizedDescriptionKey: "当前为免费签名验证版（使用局域网直连同步）。启用 iCloud 远程同步需切换至 FamilyCostCloud 目标并使用付费开发者账号签名。"
        ])
        #endif
    }

    /// Builds a privacy-sanitized CKRecord for family sync.
    /// If paid by a private account, strips account_id and masks payment_label before leaving the device.
    nonisolated static func makeCKRecord(from input: TransactionRecord, accounts: [Account], zoneID: CKRecordZone.ID) -> CKRecord {
        let tx = DatabaseManager.outbound(input, shared: Set(accounts.filter { $0.scope == .shared }.map { $0.id }))
        let recordID = CKRecord.ID(recordName: "tx_\(tx.id)", zoneID: zoneID)
        let record = CKRecord(recordType: "FamilyTransaction", recordID: recordID)

        let matchedAccount = tx.accountId.flatMap { id in accounts.first(where: { $0.id == id }) }
        let isPrivatePaid = matchedAccount?.scope == .private

        record["txId"] = tx.id as CKRecordValue
        record["ledgerId"] = tx.ledgerId as CKRecordValue
        record["accountId"] = (isPrivatePaid ? nil : tx.accountId) as CKRecordValue?
        record["targetAccountId"] = tx.targetAccountId as CKRecordValue?
        record["type"] = tx.type.rawValue as CKRecordValue
        record["amountCents"] = tx.amountCents as CKRecordValue
        record["categoryId"] = tx.categoryId as CKRecordValue
        record["merchant"] = tx.merchant as CKRecordValue
        record["note"] = tx.note as CKRecordValue
        record["occurredAt"] = tx.occurredAt as CKRecordValue
        record["paidByMemberId"] = tx.paidByMemberId as CKRecordValue
        record["paidByName"] = tx.paidByName as CKRecordValue
        record["paymentLabel"] = (isPrivatePaid ? "\(tx.paidByName)个人支付" : tx.paymentLabel) as CKRecordValue
        record["fingerprint"] = tx.sharedFingerprint as CKRecordValue
        record["isDeleted"] = (tx.isDeleted ? 1 : 0) as CKRecordValue
        record["updatedAt"] = tx.updatedAt as CKRecordValue
        record["ackRevision"] = tx.ackRevision as CKRecordValue
        record["detailsRevision"] = tx.detailsRevision as CKRecordValue
        record["categoryRevision"] = tx.categoryRevision as CKRecordValue
        record["feeCents"] = tx.feeCents as CKRecordValue
        record["refundOf"] = tx.refundOf as CKRecordValue?
        record["duplicateOf"] = tx.duplicateOf as CKRecordValue?
        record["separateFrom"] = tx.separateFrom as CKRecordValue?
        record["pendingTransfer"] = (tx.unresolvedTransfer ? 1 : 0) as CKRecordValue
        record["needsReview"] = (tx.needsReview ? 1 : 0) as CKRecordValue
        record["eventTag"] = tx.eventTag as CKRecordValue
        record["partnerAckBy"] = tx.partnerAckBy as CKRecordValue
        record["partnerComment"] = tx.partnerComment as CKRecordValue
        return record
    }

    nonisolated static func parseTransaction(from record: CKRecord) -> TransactionRecord? {
        guard let id = record["txId"] as? String,
              let ledgerId = record["ledgerId"] as? String,
              let typeRaw = record["type"] as? String,
              let type = TransactionType(rawValue: typeRaw),
              let amountCents = record["amountCents"] as? Int,
              let categoryId = record["categoryId"] as? String,
              let merchant = record["merchant"] as? String,
              let occurredAt = record["occurredAt"] as? Int64,
              let paidByMemberId = record["paidByMemberId"] as? String,
              let paidByName = record["paidByName"] as? String,
              let paymentLabel = record["paymentLabel"] as? String,
              let fingerprint = record["fingerprint"] as? String,
              let updatedAt = record["updatedAt"] as? Int64 else {
            return nil
        }
        let isDeleted = (record["isDeleted"] as? Int ?? 0) == 1
        var tx = TransactionRecord(
            id: id,
            ledgerId: ledgerId,
            accountId: record["accountId"] as? String,
            targetAccountId: record["targetAccountId"] as? String,
            type: type,
            amountCents: amountCents,
            categoryId: categoryId,
            merchant: merchant,
            note: (record["note"] as? String) ?? "",
            occurredAt: occurredAt,
            paidByMemberId: paidByMemberId,
            paidByName: paidByName,
            paymentLabel: paymentLabel,
            fingerprint: fingerprint,
            isDeleted: isDeleted,
            movedOutOfFamilyAt: nil,
            updatedAt: updatedAt
        )
        tx.ackRevision = record["ackRevision"] as? Int64 ?? 0
        tx.detailsRevision = record["detailsRevision"] as? Int64 ?? 0
        tx.categoryRevision = record["categoryRevision"] as? Int64 ?? 0
        tx.feeCents = record["feeCents"] as? Int ?? 0
        tx.refundOf = record["refundOf"] as? String
        tx.duplicateOf = record["duplicateOf"] as? String
        tx.separateFrom = record["separateFrom"] as? String
        tx.unresolvedTransfer = (record["pendingTransfer"] as? Int ?? 0) == 1
        tx.needsReview = (record["needsReview"] as? Int ?? 0) == 1
        tx.eventTag = record["eventTag"] as? String ?? ""
        tx.partnerAckBy = record["partnerAckBy"] as? String ?? ""
        tx.partnerComment = record["partnerComment"] as? String ?? ""
        return tx
    }

    func saveStateSerialization(_ serialization: CKSyncEngine.State.Serialization) {
        if let data = try? PropertyListEncoder().encode(serialization) {
            try? data.write(to: stateSerializationURL, options: .atomic)
        }
    }

    private func loadStateSerialization(from url: URL) -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func ensureFamilyZoneScheduled(engine: CKSyncEngine) {
        let zoneID = CKRecordZone.ID(zoneName: Self.familyZoneName, ownerName: CKCurrentUserDefaultName)
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }
}

final class SyncEngineDelegateBridge: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    static let shared = SyncEngineDelegateBridge()

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            await CloudKitSyncManager.shared.saveStateSerialization(update.stateSerialization)
        case .fetchedRecordZoneChanges(let changes):
            var changed = false
            for mod in changes.modifications {
                if let tx = CloudKitSyncManager.parseTransaction(from: mod.record) {
                    try? DatabaseManager.shared.upsertRemoteRecord(tx)
                    changed = true
                }
            }
            if changed {
                await MainActor.run {
                    NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
                }
            }
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges
        guard !pending.isEmpty else { return nil }

        let accounts = (try? DatabaseManager.shared.fetchActiveAccounts()) ?? []
        guard let transactions = try? DatabaseManager.shared.makeSanitizedFamilySyncPacket().familyTransactions else { return nil }
        let txMap = Dictionary(uniqueKeysWithValues: transactions.map { ("tx_\($0.id)", $0) })

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            guard let tx = txMap[recordID.recordName] else { return nil }
            return CloudKitSyncManager.makeCKRecord(from: tx, accounts: accounts, zoneID: recordID.zoneID)
        }
    }
}
