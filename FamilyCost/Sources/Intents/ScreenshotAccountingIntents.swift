import AppIntents
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

struct RecordScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "截屏自动记账"
    static var description = IntentDescription("识别微信/支付宝支付页、外卖订单或小票截图，自动入账并同步家庭账本。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "支付截图",
        supportedContentTypes: [.image],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var screenshot: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("识别 \(\.$screenshot) 并自动记账")
    }

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        guard let image = UIImage(data: screenshot.data),
              let cgImage = image.cgImage else {
            return .result(view: BillSnippetView(state: .ignored))
        }

        let lines = try recognizeTextLines(in: cgImage)
        guard let parsed = PaymentLayoutParser.parse(lines) else {
            return .result(view: BillSnippetView(state: .ignored))
        }

        let state = try await persistAndBuildState(parsed: parsed)
        return .result(view: BillSnippetView(state: state))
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
            SMSDebugLogStore.append(raw: content, outcome: "已忽略（非有效扣款或营销/失败提醒）")
            return .result(value: "已忽略：非动账短信")
        }
        let summary = try await persistSilently(parsed: parsed)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_sms")
        SMSDebugLogStore.append(raw: content, outcome: summary)
        return .result(value: summary)
    }
}

/// Zero-touch background intent for iOS Shortcuts "Transaction" (Apple Pay) automation.
struct RecordApplePayIntent: AppIntent {
    static var title: LocalizedStringResource = "Apple Pay 无感记账"
    static var description = IntentDescription("配合快捷指令「交易」自动化（立即运行），刷 Apple Pay 后自动静默入账并同步家庭账本。")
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
        let summary = try await persistSilently(parsed: parsed)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_pay")
        SMSDebugLogStore.append(raw: "Apple Pay \(merchant) \(cardName) ¥\(amount)", outcome: summary)
        return .result(value: summary)
    }
}

private func persistSilently(parsed: ParsedBill) async throws -> String {
    let resolved = try BillResolver.resolve(parsed)
    let (saved, isDuplicate) = try DatabaseManager.shared.insertTransaction(resolved.record)
    if !isDuplicate {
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
    if saved.unresolvedTransfer { return "已存入待核对转账（缺少目标账户）" }
    if isDuplicate {
        return "已去重：\(saved.merchant) \(MoneyFormat.display(saved.amountCents, hidden: MoneyFormat.isHidden))"
    }
    AutoNotifyPreference.postRecordedBanner(merchant: saved.merchant, amountCents: saved.amountCents, type: saved.type)
    let ledgerName = saved.ledgerId == DatabaseManager.familyLedgerID ? "家庭账本" : "个人账本"
    return "已记账：\(saved.merchant) \(MoneyFormat.display(saved.amountCents, hidden: MoneyFormat.isHidden)) -> \(ledgerName)"
}

private func persistAndBuildState(parsed: ParsedBill) async throws -> BillSnippetView.State {
    let resolved = try BillResolver.resolve(parsed)
    let (saved, isDuplicate) = try DatabaseManager.shared.insertTransaction(resolved.record)

    if !isDuplicate {
        await RemoteAIClassifier.shared.refineTransactionIfNeeded(saved, channel: parsed.channel.rawValue)
    }
    if !isDuplicate && saved.ledgerId == DatabaseManager.familyLedgerID {
        await CloudKitSyncManager.shared.enqueueTransactionUpload(saved)
        await RemoteCloudSyncManager.shared.syncNow(reason: "自动入账")
    }
    await MainActor.run {
        WidgetSnapshot.refresh()
        NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
    }

    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_capture")
    return .recorded(
        transaction: saved,
        reason: isDuplicate ? "重复订单已跳过" : saved.needsReview ? "请在待确认中核对" : "\(parsed.channel.rawValue) · \(resolved.routingReason)"
    )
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

// MARK: - Enhanced Top Snippet Banner (Category Pills + Inline Note + Ledger Switch + Undo)

struct BillSnippetView: View {
    enum State {
        case recorded(transaction: TransactionRecord, reason: String)
        case undone
        case ignored
    }

    let state: State

    private let quickCategoryIds = ["dining", "groceries", "transport", "shopping", "utilities"]

    var body: some View {
        switch state {
        case .ignored:
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .foregroundStyle(Color.secondary)
                Text("未识别到支付或账单内容，已静默忽略")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
            .padding(.vertical, 10)

        case .undone:
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .foregroundStyle(Color.orange)
                Text("已撤销该笔账单")
                    .font(.subheadline.weight(.medium))
            }
            .padding(.vertical, 10)

        case let .recorded(tx, reason):
            let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
            let category = BillCategory.find(tx.categoryId)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center) {
                    Label(category.name, systemImage: category.symbol)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color.teal)

                    Text(isFamily ? "家庭账本" : "个人账本")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (isFamily ? Color.green : Color.gray).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .foregroundStyle(isFamily ? Color.green : Color.secondary)

                    Spacer()

                    Text(MoneyFormat.display(tx.amountCents, hidden: MoneyFormat.isHidden))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(tx.type == .expense ? Color.red : Color.green)
                }

                HStack {
                    Text(tx.merchant)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Text(tx.paymentLabel)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }

                if !tx.note.isEmpty {
                    Label(tx.note, systemImage: "text.bubble")
                        .font(.caption)
                        .foregroundStyle(Color.teal)
                        .lineLimit(1)
                }

                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)

                // Quick category pills directly inside the top banner
                if tx.type == .expense {
                    HStack(spacing: 6) {
                        ForEach(quickCategoryIds, id: \.self) { cid in
                            let cat = BillCategory.find(cid)
                            let active = tx.categoryId == cid
                            Button(intent: UpdateTransactionCategoryIntent(transactionId: tx.id, categoryId: cid)) {
                                Text(cat.name)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        active ? Color.teal : Color(.secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                                    .foregroundStyle(active ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button(intent: ToggleTransactionLedgerIntent(transactionId: tx.id)) {
                        Text(isFamily ? "切至个人" : "转入家庭")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button(intent: AddTransactionNoteIntent(transactionId: tx.id)) {
                        Label("加备注", systemImage: "pencil.line")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.teal)

                    Button(intent: UndoTransactionIntent(transactionId: tx.id)) {
                        Text("撤销")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }
            .padding(12)
        }
    }
}
