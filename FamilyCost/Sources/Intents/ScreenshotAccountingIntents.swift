import AppIntents
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

struct RecordScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "截屏自动记账"
    static var description = IntentDescription("识别单笔支付截图，默认记入家庭账本的日常消费账户。关闭家庭自动记账后使用个人账本。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "支付截图或提取的文本",
        supportedContentTypes: [.image, .plainText],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var screenshot: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("识别 \(\.$screenshot) 并自动记账")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let recovery = "未入账。请保存支付详情截图，打开「记一笔」→ 相机 →「截图识别」核对。"
        let data = screenshot.data
        let lines:[OCRLine]
        if let image = UIImage(data:data)?.cgImage {
            do { lines = try recognizeTextLines(in:image) }
            catch {
                reportAutomation("支付截图未识别",failed:true)
                throw LedgerError(recovery)
            }
        } else {
            lines = ScreenshotPolicy.shortcutLines(data)
        }
        let detail = CaptureParser.rows(lines)
        if PaymentOrder.isMemberDetail(detail), PaymentOrder.alipayKey(detail).isEmpty {
            reportAutomation("支付截图缺少完整订单号",failed:true)
            throw LedgerError("未入账。请展开完整订单号后重新截屏，或在「记一笔」→ 相机 →「截图识别」核对。")
        }
        guard let parsed = ScreenshotPolicy.automaticBill(lines) else {
            reportAutomation("支付截图未识别",failed:true)
            if let bill = PaymentLayoutParser.parse(lines), bill.ambiguousRefundAmount || bill.ambiguousPaymentTime {
                let field = bill.ambiguousRefundAmount ? "退款到账金额" : "交易日期"
                throw LedgerError("未入账。" + field + "不清晰，请在「记一笔」→ 相机 →「截图识别」中确认。")
            }
            throw LedgerError(recovery)
        }
        let outcome = try await recordShortcutScreenshot(parsed:parsed)
        return .result(value:outcome)
    }

    private func recognizeTextLines(in cgImage: CGImage) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return OCRLine(text: top.string, box: obs.boundingBox)
        }
    }
}

/// Zero-touch background intent for iOS Shortcuts "Message" (银行短信) & "Email" (动账邮件) automations.
struct RecordBankSMSIntent: AppIntent {
    static var title: LocalizedStringResource = "银行短信/邮件无感记账"
    static var description = IntentDescription("配合快捷指令的「信息」或「电子邮件」自动化（立即运行），收到银行动账通知即后台静默记账。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "短信或邮件正文",
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var content: String

    static var parameterSummary: some ParameterSummary {
        Summary("解析 \(\.$content) 并无感记账")
    }

    @Parameter(title: "发件人（可选）")
    var sender: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if BankTextParser.isSensitiveOrOTP(content) {
            return .result(value: "已阻断：验证码/敏感信息不入账不留痕")
        }
        guard let parsed = BankTextParser.parse(content: content, sender: sender) else {
            if BankTextParser.needsRefundReview(content) {
                throw LedgerError("未入账。退款金额不明确，请核对到账明细后在「记一笔」→「退款」中补记。")
            }
            if content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                reportAutomation("银行短信缺少正文",failed:true)
                throw LedgerError("请在「我的」→「自动记账」→「短信」检查短信正文的绑定。")
            }
            return .result(value: "已忽略：非动账短信")
        }
        let summary = try await automatedResult(parsed, source:"银行短信")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_sms")
        return .result(value: summary)
    }
}

/// Receives two Shortcuts variables. No arbitrary notification content goes to sync or AI.
struct CollectPocketNoticeIntent: AppIntent {
    static var title: LocalizedStringResource = "小荷包通知待核对"
    static var description = IntentDescription("从支付宝小荷包资金变动通知提取金额、成员和方向，同步到家庭待核对列表，确认后再入账。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "通知标题") var noticeTitle: String
    @Parameter(title: "通知正文") var noticeBody: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let defaults = UserDefaults.standard
        let heading = PocketNotice.normalized(noticeTitle)
        // Record invocation even when a Shortcuts variable was bound incorrectly.
        // This is distinct from receiving a valid pocket notice or saving it.
        let invoked = Date().timeIntervalSince1970
        defaults.set(invoked,forKey:"fc_last_pocket_invocation")
        func outcome(_ text:String) {
            // Don't let an older, slower sync replace a newer invocation's result.
            guard defaults.double(forKey:"fc_last_pocket_invocation") == invoked else { return }
            defaults.set(text,forKey:"fc_last_pocket_result")
        }
        outcome("已收到指令，尚未完成")
        let content = PocketNotice.normalized(noticeBody)
        guard !heading.isEmpty, !content.isEmpty, heading != content,
              !["标题","通知标题"].contains(heading), !["正文","通知正文"].contains(content),
              !(content.hasPrefix("小荷包") && content.hasSuffix("资金变动")) else {
            outcome("请检查通知标题和正文的绑定")
            reportAutomation("小荷包通知绑定不完整",failed:true)
            throw LedgerError("请在「我的」→「自动记账」→「支付宝」核对通知标题和正文的绑定。")
        }
        // An automation can also forward the merchant's separate collection alert.
        guard heading.hasPrefix("小荷包"), heading.hasSuffix("资金变动") else {
            outcome("已忽略其他通知")
            return .result(value:"已忽略非小荷包资金变动通知")
        }
        defaults.set(Date().timeIntervalSince1970,forKey:"fc_last_pocket_notice")
        guard !defaults.bool(forKey:"fc15_localOnly") else {
            outcome("家庭自动记账已暂停")
            reportAutomation("小荷包通知已暂停",failed:true)
            throw LedgerError("请到「我的」→「记账与外观」打开「家庭自动记账」。")
        }
        guard let notice = PocketNotice.parse(title:heading,body:content) else {
            if ["失败", "撤销", "取消", "退款中", "待付款", "待确认"].contains(where: { content.contains($0) }) {
                outcome("交易未完成，已跳过")
                return .result(value:"未完成的交易不加入待核对")
            }
            defaults.set(Date().timeIntervalSince1970, forKey: PocketNotice.missedKey)
            outcome("未识别到交易，可用账单截图补录")
            reportAutomation("小荷包通知未识别",failed:true)
            return .result(value:"未识别到明确的资金变动，未入账。可用小荷包账单详情截图核对。")
        }
        do {
            try DatabaseManager.shared.enqueuePocketNotice(notice)
            defaults.set(Date().timeIntervalSince1970,forKey:"fc_last_pocket_saved")
            outcome(PocketNotice.saveResult(syncFailed:false))
            reportAutomation("小荷包通知 · 已放入待核对")
            await MainActor.run { NotificationCenter.default.post(name:.pocketInboxChanged,object:nil) }
            await RemoteCloudSyncManager.shared.syncNow(reason:"小荷包通知待核对")
            if await RemoteCloudSyncManager.shared.lastIssue != nil {
                outcome(PocketNotice.saveResult(syncFailed:true))
            }
            return .result(value:"已放入小荷包待核对，尚未入账")
        } catch {
            defaults.set(Date().timeIntervalSince1970, forKey: PocketNotice.missedKey)
            outcome("本机保存失败，请用截图补录")
            reportAutomation("小荷包通知保存失败",failed:true)
            throw error
        }
    }
}

/// Zero-touch background intent for iOS Shortcuts "Transaction" (Apple Pay) automation.
struct RecordApplePayIntent: AppIntent {
    static var title: LocalizedStringResource = "交易自动记账"
    static var description = IntentDescription("配合快捷指令的「交易」自动化，付款后在后台记录金额、商户和卡片名称。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "交易金额")
    var amount: Double

    @Parameter(title: "商户名称")
    var merchant: String

    @Parameter(title: "卡片名称")
    var cardName: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let cents = Int((abs(amount) * 100.0).rounded())
        guard cents > 0 else {
            return .result(value: "已忽略：金额为 0")
        }
        let parsed = ParsedBill(
            channel: .applePay,
            type: .expense,
            amountCents: cents,
            merchant: merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Apple Pay 消费" : merchant,
            paymentMethod: cardName,
            suggestedNote: "Apple Pay 无感入账",
            confidence: 0.98
        )
        let summary = try await automatedResult(parsed, source:"Apple Pay")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_pay")
        return .result(value: summary)
    }
}

// Store only a channel and outcome for the settings summary, never the original message.
private func reportAutomation(_ status:String, failed:Bool = false) {
    UserDefaults.standard.set(status, forKey:"fc_automation_status")
    UserDefaults.standard.set(failed, forKey:"fc_automation_error")
}

private func automatedResult(_ parsed:ParsedBill, source:String) async throws -> String {
    do {
        let result = try await persistSilently(parsed:parsed)
        let outcome = result.hasPrefix("已记账") ? "已记账" : result.hasPrefix("已去重") ? "跳过重复" : "待核对"
        reportAutomation(source + " · " + outcome)
        return result
    } catch {
        reportAutomation(source + "处理失败", failed:true)
        throw LedgerError("未能入账，请先查看「账单」→「待核对」。若没有该笔，请在「我的」→「自动记账」→「短信」核对指令配置。")
    }
}

private func persistSilently(parsed: ParsedBill) async throws -> String {
    let resolved = try BillResolver.resolve(parsed,automatic:true)
    let (saved, isDuplicate) = try DatabaseManager.shared.insertAutomated(resolved.record)
    if !isDuplicate && !saved.needsReview {
        await RemoteAIClassifier.shared.refineTransactionIfNeeded(saved, channel: parsed.channel.rawValue)
    }
    if !isDuplicate && saved.ledgerId == DatabaseManager.familyLedgerID {
        await CloudKitSyncManager.shared.enqueueTransactionUpload(saved)
        await RemoteCloudSyncManager.shared.syncNow(reason: "无感入账")
    }
    await MainActor.run {
        WidgetSnapshot.refresh()
        NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
    }
    if saved.duplicateOf != nil { return "疑似重复，等待核对" }
    if saved.requiresAccount { return "请到「账单」→「待核对」选择账户，暂未计入收支" }
    if saved.unresolvedTransfer { return "已存入待核对转账（缺少目标账户）" }
    if isDuplicate {
        return "已去重：\(saved.merchant) \(MoneyFormat.display(saved.amountCents, hidden: MoneyFormat.isHidden))"
    }
    if FamilyExpenseAlerts.enabled && FamilyExpenseAlerts.qualifies(saved) {
        DatabaseManager.shared.notifyFamilyExpenses([saved])
    } else {
        AutoNotifyPreference.postRecordedBanner(merchant: saved.merchant, amountCents: saved.amountCents, type: saved.type)
    }
    let ledgerName = saved.ledgerId == DatabaseManager.familyLedgerID ? "家庭账本" : "个人账本"
    return "已记账：\(saved.merchant) \(MoneyFormat.display(saved.amountCents, hidden: MoneyFormat.isHidden)) -> \(ledgerName)"
}

func recordShortcutScreenshot(parsed:ParsedBill) async throws -> String {
    let db = DatabaseManager.shared
    if !UserDefaults.standard.bool(forKey:"fc15_localOnly"), !parsed.orderKey.isEmpty,
       let existing = try db.familyOrder(order:parsed.orderKey,priorTransfer:parsed.priorTransfer) {
        guard existing.amountCents == parsed.amountCents else {
            throw LedgerError("该订单已记，但金额不同。请在家庭账本的「记一笔」→ 相机 →「截图识别」核对。")
        }
        if !parsed.payerLabel.isEmpty {
            let id = db.receiptPayer(parsed.payerLabel,members:try db.receiptMembers())
            if existing.type == .transfer || (id != nil && existing.paidByMemberId != id) {
                throw LedgerError("此订单已记，付款人或类型不同。请在家庭账本的「记一笔」→ 相机 →「截图识别」核对。")
            }
        }
        reportAutomation("支付截图 · 跳过重复")
        return "已记过这笔，未重复入账"
    }
    if !UserDefaults.standard.bool(forKey:"fc15_localOnly"), !parsed.payerLabel.isEmpty {
        let members = try db.receiptMembers()
        let resolvedPayer = db.receiptPayer(parsed.payerLabel,members:members)
        let account = BillResolver.screenshotAccount(type:parsed.type,method:parsed.paymentMethod,
            family:true,member:true,accounts:try db.fetchActiveAccounts())
        if let receipt = PocketNotice.receipt(parsed,pocket:account?.name ?? "日常消费") {
            let waiting = try db.pendingPocketNotices().contains(where:{ $0.id == receipt.id })
            if resolvedPayer == nil || waiting {
                guard try db.enqueuePocketReceipt(receipt) else {
                    reportAutomation("支付截图 · 跳过重复")
                    return "这笔订单已处理，未重复入账"
                }
                UserDefaults.standard.set(Date().timeIntervalSince1970,forKey:"fc_last_capture")
                reportAutomation("支付截图 · 待选付款人")
                await MainActor.run { NotificationCenter.default.post(name:.pocketInboxChanged,object:nil) }
                await RemoteCloudSyncManager.shared.syncNow(reason:"截图待核对")
                return "已放入家庭待核对，请确认付款人后入账"
            }
        }
    }
    let resolved = try BillResolver.resolve(parsed,screenshot:true)
    let (saved, isDuplicate) = try db.insertScreenshot(resolved.record,priorTransfer:parsed.priorTransfer)
    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey:"fc_last_capture")
    if isDuplicate {
        reportAutomation("支付截图 · 跳过重复")
        return "已记过这笔，未重复入账"
    }
    if saved.isFamilyBill && !saved.needsReview {
        await RemoteAIClassifier.shared.refineTransactionIfNeeded(saved,channel:parsed.channel.rawValue)
    }
    // Fetch the category actually saved by the classifier. Do not enqueue the earlier snapshot.
    let current = try db.transaction(id:saved.id)
    if let current, current.isFamilyBill {
        await CloudKitSyncManager.shared.enqueueTransactionUpload(current)
        await RemoteCloudSyncManager.shared.syncNow(reason:"自动入账")
    }
    await MainActor.run {
        WidgetSnapshot.refresh()
        NotificationCenter.default.post(name:.familyCostDataDidChange,object:nil)
    }
    guard let current else { return "已撤销这笔记录" }
    let result = current.needsReview ? "待核对，未计入余额" : "已记账"
    reportAutomation("支付截图 · " + result)
    return result
}

struct ToggleTransactionLedgerIntent: AppIntent {
    static var title: LocalizedStringResource = "切换家庭或个人账本"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "账单ID")
    var transactionId: String

    init() {}
    init(transactionId: String) {
        self.transactionId = transactionId
    }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        guard let updated = try DatabaseManager.shared.toggleTransactionLedger(id: transactionId) else {
            return .result(view: BillSnippetView(state: .ignored))
        }
        await CloudKitSyncManager.shared.enqueueTransactionUpload(updated)
        await RemoteCloudSyncManager.shared.syncNow(reason: "切换账本")
        await MainActor.run {
            NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
        }
        let label = updated.ledgerId == DatabaseManager.familyLedgerID ? "已转入家庭共同账本并记住偏好" : "已转入个人账本并记住偏好"
        return .result(view: BillSnippetView(state: .recorded(transaction: updated, reason: label)))
    }
}

struct UpdateTransactionCategoryIntent: AppIntent {
    static var title: LocalizedStringResource = "快捷修改账单分类"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "账单ID")
    var transactionId: String

    @Parameter(title: "分类ID")
    var categoryId: String

    init() {}
    init(transactionId: String, categoryId: String) {
        self.transactionId = transactionId
        self.categoryId = categoryId
    }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        guard let updated = try DatabaseManager.shared.updateTransactionCategory(id: transactionId, categoryId: categoryId) else {
            return .result(view: BillSnippetView(state: .ignored))
        }
        if updated.ledgerId == DatabaseManager.familyLedgerID {
            await CloudKitSyncManager.shared.enqueueTransactionUpload(updated)
            await RemoteCloudSyncManager.shared.syncNow(reason: "横幅改分类")
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
        }
        let catName = BillCategory.find(categoryId).name
        return .result(view: BillSnippetView(state: .recorded(transaction: updated, reason: "已改为「\(catName)」并记住该商户")))
    }
}

struct AddTransactionNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "给账单补填备注"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "账单ID")
    var transactionId: String

    @Parameter(title: "具体干了什么", requestValueDialog: IntentDialog("请输入这笔账单的备注（如：周末买菜）"))
    var note: String

    init() {}
    init(transactionId: String) {
        self.transactionId = transactionId
    }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        guard let updated = try DatabaseManager.shared.updateTransactionDetails(id: transactionId, merchant: "", note: note) else {
            return .result(view: BillSnippetView(state: .ignored))
        }
        if updated.ledgerId == DatabaseManager.familyLedgerID {
            await CloudKitSyncManager.shared.enqueueTransactionUpload(updated)
            await RemoteCloudSyncManager.shared.syncNow(reason: "横幅加备注")
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
        }
        return .result(view: BillSnippetView(state: .recorded(transaction: updated, reason: "备注已保存并同步")))
    }
}

struct UndoTransactionIntent: AppIntent {
    static var title: LocalizedStringResource = "撤销本笔自动记账"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "账单ID")
    var transactionId: String

    init() {}
    init(transactionId: String) {
        self.transactionId = transactionId
    }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        if let deleted = try DatabaseManager.shared.softDeleteTransaction(id: transactionId) {
            await CloudKitSyncManager.shared.enqueueTransactionUpload(deleted)
            await RemoteCloudSyncManager.shared.syncNow(reason: "撤销账单")
            await MainActor.run {
                NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
            }
        }
        return .result(view: BillSnippetView(state: .undone))
    }
}

struct QuickCheckFamilyBudgetIntent: AppIntent {
    static var title: LocalizedStringResource = "查看本月家庭预算"
    static var description = IntentDescription("快速查看家庭共同账本本月支出与剩余预算。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let txs = try DatabaseManager.shared.fetchTransactions(scope: .family, month: Date())
        let netCents = txs.reduce(0) { $0 + $1.netCost }
        let budget = try DatabaseManager.shared.fetchLedgers()
            .first(where: { $0.id == DatabaseManager.familyLedgerID })?.monthlyBudgetCents ?? 0
        let remaining = max(0, budget - netCents)
        if MoneyFormat.isHidden || UserDefaults.standard.bool(forKey: "fc_faceid_lock_enabled_v1") { return .result(dialog: IntentDialog("已隐藏金额")) }
        guard budget > 0 else {
            return .result(dialog: IntentDialog("本月家庭净支出 \(MoneyFormat.yuan(fromCents: netCents))，尚未设置预算。"))
        }
        return .result(dialog: IntentDialog("本月家庭净支出 \(MoneyFormat.yuan(fromCents: netCents))，预算剩余 \(MoneyFormat.yuan(fromCents: remaining))。"))
    }
}

struct FamilyCostShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: VoiceEntryIntent(), phrases: ["用\(.applicationName)记一笔"],
                    shortTitle: "一句话记账", systemImageName: "mic")
        AppShortcut(intent: AskLedgerIntent(), phrases: ["用\(.applicationName)查账"],
                    shortTitle: "查账", systemImageName: "text.bubble")
        AppShortcut(
            intent: QuickCheckFamilyBudgetIntent(),
            phrases: ["用\(.applicationName)查家庭预算", "\(.applicationName)本月花了多少"],
            shortTitle: "查家庭预算",
            systemImageName: "chart.pie.fill"
        )
    }
}

// MARK: - Shortcut receipt

struct BillSnippetView: View {
    enum State {
        case recorded(transaction: TransactionRecord, reason: String)
        case undone, ignored
    }
    let state: State

    var body: some View {
        Group {
            switch state {
            case .ignored: status("未识别到已完成的单笔交易，未入账",icon:"viewfinder")
            case .undone: status("已撤销这笔记录",icon:"arrow.uturn.backward")
            case let .recorded(tx,reason): receipt(tx,reason:reason)
            }
        }.padding(.horizontal,6).padding(.vertical,4)
    }

    private func status(_ title:String,icon:String) -> some View {
        Label(title,systemImage:icon).font(.subheadline.weight(.medium))
            .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
    }

    private func receipt(_ tx:TransactionRecord,reason:String) -> some View {
        let hidden = MoneyFormat.isHidden
        let category = BillCategory.find(tx.categoryId)
        let book = tx.isFamilyBill ? "家庭" : "个人"
        let target = hidden || tx.paymentLabel.isEmpty ? book : book + " · " + tx.paymentLabel
        let title = hidden || tx.merchant.isEmpty ? category.name : tx.merchant
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Image(systemName:"checkmark.circle.fill")
                    .foregroundStyle(LedgerPalette.pine).accessibilityHidden(true)
                Text("已记入" + target).font(.subheadline.weight(.medium)).lineLimit(2)
                Spacer(minLength:4)
                Button(intent:UndoTransactionIntent(transactionId:tx.id)) {
                    Text("撤销").font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary).frame(minWidth:44,minHeight:44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("撤销本笔记账")
            }
            ViewThatFits(in:.horizontal) {
                HStack(alignment:.center,spacing:12) {
                    identity(title,category:category,hidden:hidden).fixedSize(horizontal:true,vertical:true)
                    Spacer(minLength:4)
                    amount(tx,hidden:hidden).fixedSize()
                }
                VStack(alignment:.leading,spacing:6) {
                    amount(tx,hidden:hidden)
                    identity(title,category:category,hidden:hidden)
                }
            }
            if !reason.isEmpty && !hidden {
                Text(reason).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }.padding(.bottom,5)
    }

    private func identity(_ merchant:String,category:BillCategory,hidden:Bool) -> some View {
        HStack(spacing:10) {
            Image(systemName:category.symbol).font(.body.weight(.medium))
                .foregroundStyle(LedgerPalette.apricot)
                .frame(width:38,height:38).background(LedgerPalette.peach,in:Circle())
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(merchant).font(.headline).lineLimit(2)
                if !hidden && merchant != category.name {
                    Text(category.name).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }.accessibilityElement(children:.combine)
    }

    private func amount(_ tx:TransactionRecord,hidden:Bool) -> some View {
        Text(tx.amountLabel(hidden:hidden)).font(.system(.title2,design:.rounded,weight:.semibold))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
    }
}
