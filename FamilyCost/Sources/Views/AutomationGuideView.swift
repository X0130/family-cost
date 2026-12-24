import AppIntents
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct BackupJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ShortcutSelfCheckResult: Identifiable {
    let id = UUID()
    let title: String
    let passed: Bool
    let detail: String
}

struct AutomationGuideView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.openURL) private var openURL

    @State private var nameInput: String = ""
    @State private var provider: RemoteSyncProvider = .customHTTP
    @State private var endpointURL: String = ""
    @State private var apiKey: String = ""
    @State private var familyCode: String = ""
    @State private var copiedHint: Bool = false
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var showCSVImporter: Bool = false
    @State private var csvReportMessage: String?
    @State private var exportDocument: BackupJSONDocument = BackupJSONDocument(data: Data())
    @State private var backupMessage: String?
    @State private var showShortcutWizard: Bool = false

    @AppStorage("shortcut_icloud_link") private var savedShortcutURL: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("一键配置苹果快捷指令") {
                    Button {
                        showShortcutWizard = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "wand.and.stars")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 36, height: 36)
                                .background(Color.teal, in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一键配置自动记账快捷指令")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text("支持轻点背面截屏、银行短信/邮件、Apple Pay 无感记账与自检")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    ShortcutsLink()
                        .shortcutsLinkStyle(.automatic)
                }

                Section("家庭云同步（4G/5G 移动网络）") {
                    HStack {
                        Circle()
                            .fill(viewModel.remoteConnected ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(viewModel.remoteStatusText)
                            .font(.subheadline)
                    }

                    HStack {
                        TextField("本机称呼（如：陈默 / 林夏）", text: $nameInput)
                        Button("保存") {
                            viewModel.updateMemberName(nameInput)
                        }
                        .buttonStyle(.bordered)
                    }

                    Picker("同步服务", selection: $provider) {
                        ForEach(RemoteSyncProvider.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    TextField(
                        provider == .supabase
                            ? "Supabase URL（如 https://xxx.supabase.co）"
                            : "NAS HTTPS 地址（如 https://xxx.ts.net）",
                        text: $endpointURL
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                    TextField(
                        provider == .supabase ? "Supabase Anon Key（必填）" : "API Key（可选）",
                        text: $apiKey
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    HStack {
                        TextField("家庭同步口令（两部手机填同一个）", text: $familyCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("随机") {
                            familyCode = RemoteCloudSyncManager.generateFamilyCode()
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 12) {
                        Button("保存并立即同步") {
                            viewModel.updateMemberName(nameInput)
                            let cfg = RemoteSyncConfig(
                                provider: provider,
                                endpointURL: endpointURL,
                                apiKey: apiKey,
                                familyCode: familyCode
                            )
                            viewModel.saveRemoteConfigAndSync(cfg)
                        }
                        .buttonStyle(.borderedProminent)

                        if !familyCode.isEmpty {
                            Button(copiedHint ? "已复制" : "复制口令") {
                                UIPasteboard.general.string = familyCode
                                copiedHint = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedHint = false
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section("月末官方账单查漏去重（微信 / 支付宝 CSV）") {
                    Text("自动记账偶尔漏单时，每月导入一次微信或支付宝官方导出的 CSV 账单，自动兼容 GBK/UTF-8 编码，跳过已记账目、只补录漏网之鱼。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    Button {
                        showCSVImporter = true
                    } label: {
                        Label("导入微信 / 支付宝 CSV 查漏补录", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.teal)

                    if let csvReportMessage {
                        Text(csvReportMessage)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }

                Section("数据安全与换机备份（更新 IPA 绝不丢数据）") {
                    Text("用同一 Apple ID 直接覆盖安装新版 IPA 时，原有账单与 NAS 配置会自动保留，请勿先卸载旧版。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    Button {
                        if let data = try? DatabaseManager.shared.exportFullBackupData() {
                            exportDocument = BackupJSONDocument(data: data)
                            showExporter = true
                        } else {
                            backupMessage = "生成备份失败"
                        }
                    } label: {
                        Label("备份全部数据到「文件 / iCloud Drive」", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("从备份文件一键恢复", systemImage: "square.and.arrow.down")
                    }

                    if let msg = backupMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }

                Section("本地截屏识别测试") {
                    ForEach(SamplePaymentScreen.presets) { sample in
                        Button(sample.title) {
                            viewModel.simulateScreenshotParse(sample: sample)
                        }
                    }
                    if let status = viewModel.syncBannerText {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }

                Section("已记住的商户规则（本地优先）") {
                    if viewModel.merchantRules.isEmpty {
                        Text("在顶部确认卡片或账单里调整分类/账本后会自动记住")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(viewModel.merchantRules) { rule in
                            HStack {
                                Text(rule.merchantKey)
                                Spacer()
                                Text(BillCategory.find(rule.categoryId).name)
                                    .foregroundStyle(Color.secondary)
                                Text(rule.defaultLedgerId == DatabaseManager.familyLedgerID ? "家庭" : "个人")
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(Color.teal)
                            }
                        }
                    }
                }
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showShortcutWizard) {
                OneTapShortcutSetupSheet(savedShortcutURL: $savedShortcutURL)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "家账完整备份"
            ) { result in
                switch result {
                case .success:
                    backupMessage = "已导出完整备份（含个人/家庭账单、账户、商户规则与 NAS 配置）"
                case .failure(let err):
                    backupMessage = "导出失败：\(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showCSVImporter,
                allowedContentTypes: [.commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let report = try viewModel.importBillCSV(data: data)
                        csvReportMessage = "\(report.sourceName)：共解析 \(report.totalRows) 笔 · 自动去重跳过 \(report.skippedDuplicates) 笔 · 补录漏单 \(report.importedCount) 笔"
                    } catch {
                        csvReportMessage = "导入失败：\(error.localizedDescription)"
                    }
                case .failure(let err):
                    csvReportMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let stats = try DatabaseManager.shared.importFullBackupData(data)
                        let cfg = RemoteCloudSyncManager.shared.loadConfig()
                        provider = cfg.provider
                        endpointURL = cfg.endpointURL
                        apiKey = cfg.apiKey
                        familyCode = cfg.familyCode
                        nameInput = DatabaseManager.shared.currentMemberName
                        viewModel.reload()
                        viewModel.triggerRemoteSync(reason: "恢复备份后同步")
                        backupMessage = "已恢复 \(stats.txCount) 笔账单与 \(stats.accountCount) 个账户"
                    } catch {
                        backupMessage = "恢复失败：\(error.localizedDescription)"
                    }
                case .failure(let err):
                    backupMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
            .onAppear {
                nameInput = viewModel.memberName
                let cfg = RemoteCloudSyncManager.shared.loadConfig()
                provider = cfg.provider
                endpointURL = cfg.endpointURL
                apiKey = cfg.apiKey
                familyCode = cfg.familyCode
            }
        }
    }
}

private struct OneTapShortcutSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Binding var savedShortcutURL: String

    @AppStorage("step_backtap_done") private var stepBackTapDone = false
    @AppStorage("step_sms_done") private var stepSmsDone = false
    @AppStorage("step_applepay_done") private var stepApplePayDone = false

    @State private var selfCheckResults: [ShortcutSelfCheckResult] = []
    @State private var hintText: String?

    var body: some View {
        NavigationStack {
            List {
                Section("方式一：一键拉起系统快捷指令新建（2 个动作）") {
                    Text("点下方按钮直接打开苹果「快捷指令」新建页，只需添加 2 步：① 截屏 → ② 家账 · 截屏自动记账（参数选“截屏”）。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    Button {
                        UIPasteboard.general.string = "截屏自动记账"
                        hintText = "已复制动作名「截屏自动记账」，正在打开快捷指令..."
                        if let url = URL(string: "shortcuts://create-shortcut") {
                            openURL(url)
                        }
                    } label: {
                        Label("一键打开快捷指令新建页", systemImage: "plus.app.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.teal)

                    Button {
                        if let url = URL(string: "shortcuts://") {
                            openURL(url)
                        }
                    } label: {
                        Label("一键打开快捷指令（配置短信/Apple Pay 自动化）", systemImage: "bolt.horizontal.circle.fill")
                    }

                    ShortcutsLink()
                        .shortcutsLinkStyle(.automatic)
                }

                Section("方式二：iCloud 快捷指令链接一键导入（夫妻共享）") {
                    Text("在一部手机建好后点「共享 -> 拷贝 iCloud 链接」贴在下方，另一部手机点按钮即可 1 秒安装。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    TextField("https://www.icloud.com/shortcuts/...", text: $savedShortcutURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button {
                        let trimmed = savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let url = URL(string: trimmed), trimmed.hasPrefix("https://") {
                            openURL(url)
                        } else {
                            hintText = "请先粘贴有效的 https://www.icloud.com/shortcuts/... 链接"
                        }
                    } label: {
                        Label("一键安装 iCloud 快捷指令", systemImage: "icloud.and.arrow.down.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("配置完成清单") {
                    Toggle("已绑定轻点背面两下 -> 截屏自动记账", isOn: $stepBackTapDone)
                    Toggle("已配置银行短信/邮件「立即运行」无感自动化", isOn: $stepSmsDone)
                    Toggle("已配置 Apple Pay「交易 · 立即运行」无感自动化", isOn: $stepApplePayDone)
                }

                Section("内置一键自检（验证所有识别引擎）") {
                    Button {
                        runFullSelfCheck()
                    } label: {
                        Label("立即运行 4 项识别引擎自检", systemImage: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.teal)

                    ForEach(selfCheckResults) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(item.passed ? Color.green : Color.red)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }

                    if let hintText {
                        Text(hintText)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }
            }
            .navigationTitle("一键配置快捷指令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func runFullSelfCheck() {
        var results: [ShortcutSelfCheckResult] = []

        // 1. Standard WeChat Pay screenshot layout
        let wechatLines = [
            OCRLine(text: "支付成功", box: CGRect(x: 0.35, y: 0.80, width: 0.30, height: 0.035)),
            OCRLine(text: "山姆会员商店", box: CGRect(x: 0.30, y: 0.72, width: 0.40, height: 0.030)),
            OCRLine(text: "¥328.50", box: CGRect(x: 0.25, y: 0.62, width: 0.50, height: 0.068)),
            OCRLine(text: "支付方式", box: CGRect(x: 0.08, y: 0.44, width: 0.22, height: 0.025)),
            OCRLine(text: "微信亲属卡", box: CGRect(x: 0.65, y: 0.44, width: 0.27, height: 0.025))
        ]
        if let p = PaymentLayoutParser.parse(wechatLines), p.amountCents == 32850, p.merchant.contains("山姆") {
            results.append(ShortcutSelfCheckResult(title: "微信/支付宝标准支付页解析", passed: true, detail: "识别到 \(p.merchant) ¥328.50（\(p.paymentMethod)）"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "微信/支付宝标准支付页解析", passed: false, detail: "未能正确解析标准支付页"))
        }

        // 2. Non-standard takeaway order page (skip discount/full price, extract real total + item note)
        let takeawayLines = [
            OCRLine(text: "老乡鸡(软件园店)", box: CGRect(x: 0.18, y: 0.82, width: 0.60, height: 0.030)),
            OCRLine(text: "肥西老母鸡汤", box: CGRect(x: 0.10, y: 0.66, width: 0.40, height: 0.025)),
            OCRLine(text: "满减优惠 -¥11.20", box: CGRect(x: 0.10, y: 0.52, width: 0.50, height: 0.025)),
            OCRLine(text: "配送费 ¥3.00", box: CGRect(x: 0.10, y: 0.45, width: 0.40, height: 0.025)),
            OCRLine(text: "实付款", box: CGRect(x: 0.10, y: 0.34, width: 0.20, height: 0.030)),
            OCRLine(text: "¥46.80", box: CGRect(x: 0.70, y: 0.34, width: 0.22, height: 0.038))
        ]
        if let p = PaymentLayoutParser.parse(takeawayLines), p.amountCents == 4680 {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: true, detail: "抓准实付款 ¥46.80，自动提取备注「\(p.suggestedNote)」"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: false, detail: "非标实付款提取异常"))
        }

        // 3. Zero-touch Bank SMS parsing
        let sms = "【工商银行】您尾号6019储蓄卡04月12日微信快捷支付支出人民币264.00元，交易对方：山姆会员商店。"
        if let p = BankTextParser.parse(content: sms, sender: "95588"), p.amountCents == 26400, p.paymentMethod.contains("6019") {
            results.append(ShortcutSelfCheckResult(title: "银行短信/邮件无感解析", passed: true, detail: "识别到 \(p.merchant) ¥264.00 · \(p.paymentMethod)"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "银行短信/邮件无感解析", passed: false, detail: "短信解析失败"))
        }

        // 4. Local NLP classification + Family routing
        let sampleReceipt = ParsedBill(channel: .paperReceipt, type: .expense, amountCents: 11860, merchant: "社区果蔬生鲜店", paymentMethod: "零钱", suggestedNote: "排骨、西红柿", confidence: 0.8)
        if let resolved = try? BillResolver.resolve(sampleReceipt),
           resolved.record.ledgerId == DatabaseManager.familyLedgerID,
           resolved.record.categoryId == "groceries" {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: true, detail: "「社区果蔬生鲜店」-> 家庭账本 · 买菜日用"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: false, detail: "路由结果不符合预期"))
        }

        selfCheckResults = results
        hintText = results.allSatisfy(\.passed) ? "4 项核心识别与分流引擎全部验证通过" : "部分项未通过，请检查明细"
    }
}
