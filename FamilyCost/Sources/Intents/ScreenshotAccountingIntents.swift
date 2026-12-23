import AppIntents
import SwiftUI
import UIKit
import Vision

struct RecordScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "截屏自动记账"
    static var description = IntentDescription("识别微信/支付宝支付截屏，自动入账并同步家庭共享账本。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "支付截图")
    var screenshot: IntentFile

    func perform() async throws -> some IntentResult & ShowsSnippetView {
        guard let image = UIImage(data: screenshot.data),
              let cgImage = image.cgImage else {
            return .result(view: BillSnippetView(state: .ignored))
        }

        let lines = try recognizeTextLines(in: cgImage)
        guard let parsed = PaymentLayoutParser.parse(lines) else {
            return .result(view: BillSnippetView(state: .ignored))
        }

        let resolved = try BillResolver.resolve(parsed)
        let (saved, isDuplicate) = try DatabaseManager.shared.insertTransaction(resolved.record)

        if !isDuplicate && saved.ledgerId == DatabaseManager.familyLedgerID {
            await CloudKitSyncManager.shared.enqueueTransactionUpload(saved)
            await RemoteCloudSyncManager.shared.syncNow(reason: "截屏入账")
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
        }

        return .result(
            view: BillSnippetView(
                state: .recorded(
                    transaction: saved,
                    reason: isDuplicate ? "已自动去重" : resolved.routingReason
                )
            )
        )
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
        let label = updated.ledgerId == DatabaseManager.familyLedgerID ? "已转入家庭共同账本并同步" : "已转入个人账本"
        return .result(view: BillSnippetView(state: .recorded(transaction: updated, reason: label)))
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

// MARK: - Lightweight Top Snippet Banner

struct BillSnippetView: View {
    enum State {
        case recorded(transaction: TransactionRecord, reason: String)
        case undone
        case ignored
    }

    let state: State

    var body: some View {
        switch state {
        case .ignored:
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.secondary)
                Text("未识别到支付页面，已忽略")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)

        case .undone:
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .foregroundStyle(.orange)
                Text("已撤销该笔账单")
                    .font(.subheadline.weight(.medium))
            }
            .padding(.vertical, 10)

        case let .recorded(tx, reason):
            let isFamily = tx.ledgerId == DatabaseManager.familyLedgerID
            let category = BillCategory.find(tx.categoryId)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Label(category.name, systemImage: category.symbol)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.teal)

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

                    Text(tx.formattedAmount)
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
                        .foregroundStyle(.secondary)
                }

                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button(intent: ToggleTransactionLedgerIntent(transactionId: tx.id)) {
                        Text(isFamily ? "切至个人" : "转入家庭")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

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
