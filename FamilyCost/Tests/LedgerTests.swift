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

    func testHouseholdOrderAcrossMembersAndDevices() throws {
        let a = try database(), b = try database()
        var first = row()
        first.fingerprint = PaymentOrder.key("2024021200000000000000001234",type:.expense)
        let account = Account(id:"acc_shared_pot",ledgerId:first.ledgerId,name:"日常消费",scope:.shared,
            type:.wallet,matchKeywordsJSON:"[]",initialBalanceCents:0,anchorAt:0,isDeleted:false,updatedAt:1)
        try a.saveAccount(account)
        try b.saveAccount(account)
        let saved = try a.insertScreenshot(first).record
        var second = first
        second.id = UUID().uuidString
        second.paidByMemberId = "partner"
        second.paidByName = "另一位成员"
        second.merchant = "打车"
        second.occurredAt += 3600
        let offline = try b.insertScreenshot(second).record
        XCTAssertEqual(saved.id,offline.id)
        XCTAssertTrue(try a.insertScreenshot(second).isDuplicate)
        XCTAssertTrue(try a.insertReviewedCapture([second],choices:[:]).inserted.isEmpty)
        try a.upsertRemoteRecord(offline)
        try b.upsertRemoteRecord(saved)
        XCTAssertEqual(try a.fetchTransactions(scope:.family).count,1)
        XCTAssertEqual(try b.fetchTransactions(scope:.family).count,1)
        var legacy = first
        legacy.id = "old-uuid"
        try a.upsertRemoteRecord(legacy)
        XCTAssertEqual(try a.fetchTransactions(scope:.family).count,1)
        XCTAssertEqual(try a.transaction(id:legacy.id)?.duplicateOf,saved.id)
        second.amountCents += 1
        XCTAssertThrowsError(try a.insertScreenshot(second))
        var different = first
        different.fingerprint = PaymentOrder.key("2024021200000000000000001235",type:.expense)
        XCTAssertFalse(try a.insertScreenshot(different).isDuplicate)
        XCTAssertEqual(try a.fetchTransactions(scope:.family).count,2)
    }

    func testMissingAccountCannotAffectTotalsAndOldReviewCannotDelete() throws {
        let db = try database()
        var first = row()
        first.accountId = nil
        first.fingerprint = "capture:first"
        let held = try db.insertScreenshot(first).record
        XCTAssertTrue(held.requiresAccount)
        XCTAssertTrue(try db.fetchTransactions(scope:.family).isEmpty)
        var second = row()
        second.fingerprint = "sms-event:second"
        second.merchant = "不同渠道商户名"
        let copy = try db.insertAutomated(second).record
        XCTAssertEqual(copy.duplicateOf,held.id)
        _ = try db.softDeleteTransaction(id:held.id)
        XCTAssertNil(try db.reviewOriginals([copy])[copy.id])
        XCTAssertThrowsError(try db.softDeleteTransaction(id:copy.id,keeping:held,expected:copy))
        XCTAssertNotNil(try db.transaction(id:copy.id))
    }

    func testAlipayOrderCorrectionAndTransfer() throws {
        let db = try database()
        let number = "2024021200000000000000005678"
        let key = PaymentOrder.key(number,type:.expense)
        let prior = PaymentOrder.priorTransferKey(number)
        var t = row(.transfer)
        t.accountId = nil
        t.fingerprint = prior
        let saved = try db.insertTransaction(t).record
        XCTAssertTrue(saved.unresolvedTransfer)
        var s = row()
        s.accountId = nil
        s.fingerprint = key
        XCTAssertTrue(try db.insertScreenshot(s,priorTransfer:prior).isDuplicate)
        let corrected = try db.correctOrder(saved,order:key,priorTransfer:prior,payer:"other",name:"乙",
                                              purpose:"打车",category:"transport",account:nil)
        XCTAssertEqual(corrected.id,saved.id)
        XCTAssertFalse(corrected.unresolvedTransfer)
        XCTAssertEqual(corrected.type,.expense)
        XCTAssertEqual(corrected.paidByMemberId,"other")
        XCTAssertThrowsError(try db.correctOrder(saved,order:key,priorTransfer:prior,payer:"P",name:"甲",
                                                  purpose:"打车",category:"transport",account:nil))
        t.fingerprint = PaymentOrder.key(number,type:.transfer)
        XCTAssertTrue(try db.insertTransaction(t).isDuplicate)
        let fixed = try db.correctOrder(corrected,order:key,priorTransfer:prior,payer:"P",name:"甲",
                                          purpose:"忽略",category:"dining",account:nil)
        XCTAssertEqual(fixed.paidByMemberId,"P")
        XCTAssertEqual(fixed.merchant,"打车")
        XCTAssertEqual(try db.fetchTransactions(scope:.family).count,1)
        XCTAssertEqual(try db.fetchTransactions(scope:.family).first?.amountCents,2000)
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

    func testAmountExpressions() {
        XCTAssertEqual(MoneyFormat.expressionCents("0.10+0.20"), 30)
        XCTAssertEqual(MoneyFormat.expressionCents("19.99+1,01-5"), 1600)
        XCTAssertEqual(MoneyFormat.expressionCents("5-5"), 0)
        for text in ["", "2+", "5--3", "0.005", "2x3", "9999999999.99+0.01"] {
            XCTAssertNil(MoneyFormat.expressionCents(text))
        }
        XCTAssertEqual(MoneyFormat.display(1500, hidden: true), "¥****")
    }

    func testScopedSearchAndAtomicEdits() throws {
        let db = try database()
        let expense = row()
        _ = try db.insertTransaction(expense, manual: true)
        var draft = expense
        draft.ledgerId = DatabaseManager.personalLedgerID
        draft.note = "已修改"
        draft.categoryId = "shopping"
        let saved = try db.saveEdit(original: expense, draft: draft, remember: false)
        XCTAssertThrowsError(try db.saveEdit(original: expense, draft: expense, remember: false))
        XCTAssertThrowsError(try db.toggleTransactionLedger(id: saved.id, expectedLedger: expense.ledgerId))
        let end = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(try db.fetchTransactions(scope: .personal, interval: DateInterval(start: end.addingTimeInterval(-50), end: end)).isEmpty)
        XCTAssertTrue(try db.fetchTransactions(scope: .family).isEmpty)
        let rows = try db.fetchTransactions(scope: .personal, interval: DateInterval(start: end, duration: 10),
                                            accountID: "acc_shared_pot", limit: 1)
        XCTAssertEqual(rows, [saved])
        XCTAssertEqual(rows.first?.note, draft.note)
        XCTAssertEqual(rows.first?.categoryId, draft.categoryId)
    }

    func testLinkedRefundFollowsCategoryButCannotMoveAlone() throws {
        let db = try database()
        let expense = row()
        _ = try db.insertTransaction(expense, manual: true)
        var refund = row(.refund)
        refund.refundOf = expense.id
        _ = try db.insertTransaction(refund, manual: true)
        var draft = expense
        draft.categoryId = "medical"
        let saved = try db.saveEdit(original: expense, draft: draft, remember: false)
        XCTAssertEqual(try db.transaction(id: refund.id)?.categoryId, draft.categoryId)
        draft.ledgerId = DatabaseManager.personalLedgerID
        draft.note = "不应写入"
        XCTAssertThrowsError(try db.saveEdit(original: saved, draft: draft, remember: false))
        XCTAssertEqual(try db.transaction(id: expense.id), saved)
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
