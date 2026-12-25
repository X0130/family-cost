import XCTest
@testable import FamilyCost

final class LedgerTests: XCTestCase {
    private func database() throws -> DatabaseManager {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return try DatabaseManager(testFile: url.appendingPathComponent("test.sqlite"))
    }

    private func row(_ type: TransactionType = .expense) -> TransactionRecord {
        TransactionRecord(id: UUID().uuidString, ledgerId: DatabaseManager.familyLedgerID,
            accountId: "acc_shared_pot", targetAccountId: nil, type: type, amountCents: 2000,
            categoryId: "dining", merchant: "咖啡", note: "备注", occurredAt: 100,
            paidByMemberId: "P", paidByName: "成员", paymentLabel: "支付", fingerprint: "capture",
            isDeleted: false, updatedAt: 100)
    }

    func testDedupAndReview() throws {
        let db = try database()
        var a = row()
        a.fingerprint = "order:1"
        _ = try db.insertTransaction(a)
        XCTAssertTrue(try db.insertTransaction(a).isDuplicate)
        let second = try db.insertTransaction(row()).record
        XCTAssertEqual(second.duplicateOf, a.id)
        XCTAssertEqual(try db.fetchAccountBalanceSummaries().map(\.currentBalanceCents).reduce(0,+), -2000)
        _ = try db.confirmTransactionReview(id: second.id)
        _ = try db.insertTransaction(row(), manual: true)
        XCTAssertEqual(try db.fetchAccountBalanceSummaries().map(\.currentBalanceCents).reduce(0,+), -6000)
    }

    func testTransferAndRollback() throws {
        let db = try database()
        var t = row(.transfer)
        XCTAssertThrowsError(try db.insertTransaction(t, manual: true))
        t.targetAccountId = "acc_shared_debit"
        t.feeCents = 50
        _ = try db.insertTransaction(t, manual: true)
        XCTAssertEqual(try db.fetchAccountBalanceSummaries().map(\.currentBalanceCents).reduce(0,+), -50)
        var bad = row()
        bad.amountCents = 0
        XCTAssertThrowsError(try db.insertBatch([row(),bad]))
        XCTAssertEqual(try db.fetchAllFamilyTransactions().count,1)
    }

    func testRefundLimitsAndPrivacy() throws {
        let db = try database()
        let expense = row()
        _ = try db.insertTransaction(expense)
        var refund = row(.refund)
        refund.refundOf = expense.id
        refund.occurredAt += 40 * 86400
        refund.amountCents = 1500
        XCTAssertEqual(try db.insertTransaction(refund,manual:true).record.netCost,-1500)
        refund.id = UUID().uuidString
        XCTAssertThrowsError(try db.insertTransaction(refund,manual:true))
        let a = row()
        _ = try db.insertTransaction(a,manual:true)
        _ = try db.toggleTransactionLedger(id:a.id)
        _ = try db.updateTransactionDetails(id:a.id,merchant:"私有",note:"隐藏")
        let marker = try XCTUnwrap(db.makeSanitizedFamilySyncPacket().familyTransactions.first { $0.id == a.id })
        XCTAssertTrue(marker.isDeleted)
        XCTAssertEqual(marker.amountCents,0)
        XCTAssertEqual(marker.merchant + marker.note + marker.fingerprint + marker.paymentLabel,"")
        XCTAssertNil(marker.accountId)
        XCTAssertEqual(try JSONDecoder().decode(TransactionRecord.self,from:JSONEncoder().encode(marker)),marker)
    }

    func testCashAndCSV() {
        XCTAssertEqual(MoneyFormat.parse("19.99"),1999)
        XCTAssertNil(MoneyFormat.parse("19.999"))
        let csv = "交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号\n2026-01-01 12:00:00,消费,咖啡,饮料,支出,19.99,零钱,成功,123456789"
        let rows = BillCSVImporter.parseRows(from: csv).rows
        XCTAssertEqual(rows.first?.orderId,"123456789")
        XCTAssertEqual(rows.first?.amountCents,1999)
    }
}
