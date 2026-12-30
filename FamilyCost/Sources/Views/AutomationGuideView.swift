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
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: AppViewModel

    @State private var includeSyncSettings = false
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var showCSVImporter: Bool = false
    @State private var restorePlan: RestorePreview?
    @State private var exportDocument: BackupJSONDocument = BackupJSONDocument(data: Data())
    @State private var backupMessage: String?
    @State private var csvReportMessage: String?
    @State private var showShortcutWizard: Bool = false

    @AppStorage("fc_hide_amounts") private var hideAmounts: Bool = false
    @State private var faceIDEnabled: Bool = AppLockManager.shared.isLockEnabled
    @State private var autoNotifyEnabled: Bool = AutoNotifyPreference.isEnabled
    @State private var notifyHint: String?
    @AppStorage("fc_default_ledger") private var defaultLedger = "family"
    @AppStorage("fc_last_sms") private var lastSMS = 0.0
    @AppStorage("fc_last_pay") private var lastPay = 0.0
    @AppStorage("fc_last_capture") private var lastCapture = 0.0
    @AppStorage("shortcut_icloud_link") private var savedShortcutURL: String = "https://www.icloud.com/shortcuts/a3aedddf07dd46398c426a7e22ebbb09"
    @AppStorage("shortcut_sms_icloud_link") private var savedSMSShortcutURL: String = "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4"

    var body: some View {
        NavigationStack {
            List {
                if viewModel.scope != .personal { FamilyHeader() }
                else {
                    NavigationLink { FamilyProfiles() } label: { Label("头像与昵称",systemImage:"person.crop.circle") }
                }
                NavigationLink { SafetyCenter() } label: { Label("数据安全中心",systemImage:"checkmark.shield") }
                NavigationLink { CategoryStudio() } label: { Label("分类与预算",systemImage:"square.grid.2x2") }
                if viewModel.scope != .personal { NavigationLink { FamilyActivity() } label: { Label("家庭动态与周报",systemImage:"person.2") } }
                NavigationLink { HomePreferences() } label: { Label("外观与偏好", systemImage: "paintpalette") }
                if viewModel.scope != .personal {
                Section {
                    NavigationLink {
                        CloudSyncSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill((viewModel.remoteConnected ? Color.teal : Color.orange).opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: viewModel.remoteConnected ? "icloud.fill" : "icloud.slash")
                                    .foregroundStyle(viewModel.remoteConnected ? Color.teal : Color.orange)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("家庭云同步")
                                        .font(.subheadline.weight(.semibold))
                                    Text(viewModel.memberName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(Color.teal)
                                }
                                Text(viewModel.remoteStatusText)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Button {
                        viewModel.triggerRemoteSync(reason: "手动同步")
                    } label: {
                        Label("立即同步家庭账本", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(.teal)
                } header: {
                    Text("家庭同步")
                }
                }

                DisclosureGroup("自动记账") {
                    Button { showShortcutWizard = true } label: {
                        Label("安装与设置快捷指令", systemImage: "wand.and.stars")
                    }
                    activity("银行短信", lastSMS)
                    activity("Apple Pay", lastPay)
                    activity("支付截图", lastCapture)
                    NavigationLink { ClassificationSettings() } label: {
                        Label("智能分类", systemImage: "sparkles")
                    }
                }

                Section("偏好设置") {
                    if viewModel.scope == .all {
                    Picker("从「全部」记账时默认使用", selection: $defaultLedger) {
                        Text("家庭").tag("family")
                        Text("个人").tag("personal")
                    }
                    }
                    NavigationLink { privacySettings } label: {
                        Label("隐私与提醒", systemImage: "lock.shield")
                    }
                    NavigationLink { rulesList } label: {
                        Label("商户规则", systemImage: "tag")
                    }
                }
                DisclosureGroup("数据管理") {
                    NavigationLink { RecentlyDeleted() } label: { Label("最近删除", systemImage: "trash") }
                    NavigationLink { dataManagement } label: {
                        Label("导入、备份与恢复", systemImage: "externaldrive")
                    }
                }
            }
            .navigationTitle("设置")
            .ledgerAlert(viewModel)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showShortcutWizard) {
                OneTapShortcutSetupSheet(savedShortcutURL: $savedShortcutURL, savedSMSShortcutURL: $savedSMSShortcutURL)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "FamilyCost完整备份"
            ) { result in
                switch result {
                case .success:
                    backupMessage = "已导出账本备份，请妥善保管"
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
                    Task { @MainActor in
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let report = try await viewModel.importBillCSV(data: data)
                        csvReportMessage = "\(report.sourceName)：共解析 \(report.totalRows) 笔 · 自动去重跳过 \(report.skippedDuplicates) 笔 · 新增记录 \(report.importedCount) 笔（含待确认 \(report.reviewCount) 笔）"
                    } catch {
                        csvReportMessage = "导入失败：\(error.localizedDescription)"
                    }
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
                        restorePlan = try RestorePreview(data:data, settings:includeSyncSettings)
                    } catch {
                        backupMessage = "恢复失败：\(error.localizedDescription)"
                    }
                case .failure(let err):
                    backupMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
            .sheet(item:$restorePlan) { plan in RestorePreviewPage(plan:plan) }
        }
    }

    private func activity(_ name: String, _ timestamp: Double) -> some View {
        LabeledContent(name) {
            if timestamp > 0 {
                Text("上次处理 \(Date(timeIntervalSince1970: timestamp).formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("暂无成功记录")
            }
        }
        .font(.subheadline)
    }

    private var privacySettings: some View {
        Form {
            Section("隐私与提醒") {
                Toggle("面容 ID 解锁保护", isOn: $faceIDEnabled)
                    .onChange(of: faceIDEnabled) { _, newValue in
                        AppLockManager.shared.isLockEnabled = newValue
                    }

                Toggle("隐藏金额", isOn: $hideAmounts)

                Toggle("自动记账通知", isOn: $autoNotifyEnabled)
                    .onChange(of: autoNotifyEnabled) { _, newValue in
                        AutoNotifyPreference.requestPermissionAndEnable(newValue) { granted in
                            autoNotifyEnabled = granted
                            notifyHint = newValue && !granted ? "请在系统设置 -> 通知 -> FamilyCost 中允许通知" : nil
                        }
                    }

                if let notifyHint {
                    Text(notifyHint)
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                } else {
                    Text("短信或 Apple Pay 入账后显示通知。隐藏金额时只显示交易类型。")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
            }

        }
        .navigationTitle("隐私与提醒")
    }

    private var filteredRules: [MerchantRule] {
        viewModel.merchantRules.filter { viewModel.scope.matches(family:$0.defaultLedgerId == DatabaseManager.familyLedgerID) }
    }
    private var rulesList: some View {
        List {
            // 5. Local Merchant Rules
            Section("已记住的商户规则（\(filteredRules.count) 条）") {
                if filteredRules.isEmpty {
                    Text("编辑支出时，开启「记住这个商户的分类和账本」即可添加规则。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                } else {
                    ForEach(filteredRules) { rule in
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
        .navigationTitle("商户规则")
    }

    private var dataManagement: some View {
        List {
            // 3. Monthly Official WeChat / Alipay CSV Reconciler
            Section("微信与支付宝账单") {
                Text("自动记账偶尔漏单时，导入微信或支付宝导出的 CSV 账单，按北京时间解析，支持 GBK/UTF-8 编码，相同订单自动跳过，疑似重复或转账信息不全的记录暂不计入余额。")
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

            // 4. Backup & Restore
            Section("数据安全与换机备份") {
                Toggle("导入和导出时包含同步配置", isOn: $includeSyncSettings)
                Text(includeSyncSettings ? "JSON 包含明文同步口令和密钥，请妥善保管。只恢复自己的备份。" : "默认只备份账本数据，导入时保留本机同步设置。").font(.caption)
                Button {
                    if let data = try? DatabaseManager.shared.exportFullBackupData(includeSyncSettings: includeSyncSettings) {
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
                    Label("选择备份并预览差异", systemImage: "square.and.arrow.down")
                }

                if let msg = backupMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(Color.teal)
                }
            }

        }
        .navigationTitle("导入、备份与恢复")
    }
}

private struct ClassificationSettings: View {
    @State private var aiEnabled = RemoteAIClassifier.isEnabled
    @State private var aiTestStatus: String?
    @State private var testing = false
    @State private var success = false

    var body: some View {
        Form {
            Section {
                Toggle("通义千问自动分类", isOn: $aiEnabled)
                    .onChange(of: aiEnabled) { _, newValue in
                        RemoteAIClassifier.isEnabled = newValue
                    }
                Text("先在本机记账。遇到未分类的陌生商户，家庭服务器会将商户名和支付渠道发给通义千问。调用可能消耗百炼额度。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                Button("测试通义千问 AI 分类（样例：途虎养车）") {
                    aiTestStatus = "正在测试…"
                    testing = true
                    success = false
                    Task {
                        let (category, detail) = await RemoteAIClassifier.shared.classifyMerchant(merchant: "途虎养车", channel: "微信支付")
                        aiTestStatus = detail
                        success = category != nil
                        testing = false
                    }
                }
                .disabled(testing || !aiEnabled)
                if let aiTestStatus {
                    Text(aiTestStatus)
                        .font(.footnote)
                        .foregroundStyle(success ? Color.teal : Color.secondary)
                }
            } header: {
                Text("陌生商户")
            }

        }
        .navigationTitle("智能分类")
    }
}

// MARK: - Hidden Secondary Page for Sensitive Cloud Sync Configuration

private struct CloudSyncSettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var nameInput: String = ""
    @State private var syncMode: SyncTransportMode = SyncTransportMode.parse(nil)
    @State private var provider: RemoteSyncProvider = .customHTTP
    @State private var endpointURL: String = ""
    @State private var apiKey: String = ""
    @State private var familyCode: String = ""
    @State private var expanded = false
    @State private var revealSecrets: Bool = false
    @State private var copiedHint: Bool = false

    var body: some View {
        Form {
            Section("同步方式与连接状态") {
                Picker("同步模式", selection: $syncMode) {
                    ForEach(SyncTransportMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.remoteConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(viewModel.remoteStatusText)
                        .font(.subheadline)
                }
                TextField("本机称呼（如：陈默 / 林夏）", text: $nameInput)
            }

            if syncMode == .offline {
                Section {
                    Text("当前账本只保存在这台设备。切换同步方式并保存后才会连接家人。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if syncMode.usesLocalWifi {
                Section("同 Wi-Fi / 局域网自动同步") {
                    Text("两部手机连入同一个 Wi-Fi（或开启蓝牙靠近）时，自动加密发现并秒级同步家庭账本、共享账户与存钱罐，无需 NAS 或公网。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Button("立即搜索同一 Wi-Fi 下的配偶手机") {
                        MultipeerSyncManager.shared.restartDiscovery()
                    }.disabled(!viewModel.remoteConfig.syncMode.usesLocalWifi)
                    .tint(.teal)
                }
            }

            if syncMode.usesNAS {
                Text("想从空白开始，请生成新的家庭口令。使用旧口令会合并旧账本中的家庭数据。")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("高级连接设置", isExpanded: $expanded) {
                    Picker("同步服务", selection: $provider) {
                        ForEach(RemoteSyncProvider.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    if revealSecrets {
                        TextField(
                            provider == .supabase
                                ? "Supabase URL"
                                : "NAS HTTPS 地址（如 https://xxx.ts.net）",
                            text: $endpointURL
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                        TextField("API Key / Anon Key", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("家庭同步口令", text: $familyCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    } else {
                        HStack {
                            Text("NAS 地址")
                                .foregroundStyle(Color.secondary)
                            Spacer()
                            Text(endpointURL.isEmpty ? "未填写" : "••••••••")
                                .foregroundStyle(Color.secondary)
                        }
                        HStack {
                            Text("API Key")
                                .foregroundStyle(Color.secondary)
                            Spacer()
                            Text(apiKey.isEmpty ? "未填写" : "••••••••")
                                .foregroundStyle(Color.secondary)
                        }
                        HStack {
                            Text("家庭口令")
                                .foregroundStyle(Color.secondary)
                            Spacer()
                            Text(familyCode.isEmpty ? "未填写" : "••••••••")
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    Toggle("显示明文配置信息", isOn: $revealSecrets)

                    HStack(spacing: 12) {
                        Button("生成随机口令") {
                            familyCode = RemoteCloudSyncManager.generateFamilyCode()
                            revealSecrets = true
                        }
                        .buttonStyle(.bordered)

                        if !familyCode.isEmpty {
                            Button(copiedHint ? "已复制口令" : "复制口令发给配偶") {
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

            }
        }
        .navigationTitle("云同步配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    viewModel.updateMemberName(nameInput)
                    let cfg = RemoteSyncConfig(
                        syncMode: syncMode,
                        provider: provider,
                        endpointURL: endpointURL,
                        apiKey: apiKey,
                        familyCode: familyCode
                    )
                    viewModel.saveRemoteConfigAndSync(cfg)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .onAppear {
            nameInput = viewModel.memberName
            let cfg = RemoteCloudSyncManager.shared.loadConfig()
            syncMode = cfg.syncMode
            provider = cfg.provider
            endpointURL = cfg.endpointURL
            apiKey = cfg.apiKey
            familyCode = cfg.familyCode
            // Automatically show plain text only if not configured yet
            expanded = !cfg.isConfigured
            revealSecrets = !cfg.isConfigured
        }
    }
}

// MARK: - Honest Working Shortcuts Setup & Self-Check Sheet

private struct OneTapShortcutSetupSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Binding var savedShortcutURL: String
    @Binding var savedSMSShortcutURL: String

    @AppStorage("step_backtap_done") private var stepBackTapDone = false
    @AppStorage("step_sms_done") private var stepSmsDone = false
    @AppStorage("step_applepay_done") private var stepApplePayDone = false

    @State private var selfCheckResults: [ShortcutSelfCheckResult] = []
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var smsLogs: [SMSDebugLogEntry] = []
    @State private var hintText: String?

    private var hasValidIcloudLink: Bool {
        savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("https://www.icloud.com/shortcuts/")
    }

    var body: some View {
        NavigationStack {
            List {
                if hasValidIcloudLink {
                    Section("安装快捷指令") {
                        Button {
                            if let url = URL(string: savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                openURL(url)
                            }
                        } label: {
                            Label("一键安装「截屏自动记账」快捷指令", systemImage: "icloud.and.arrow.down.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)

                        Button {
                            let target = savedSMSShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let url = URL(string: target.hasPrefix("https://") ? target : "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4") {
                                openURL(url)
                            }
                        } label: {
                            Label("一键安装「银行短信自动记账」快捷指令", systemImage: "message.badge.filled.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                }

                DisclosureGroup("自定义截屏快捷指令") {
                    Text("苹果系统限制：App 不能直接往空白快捷指令里写入动作，只有通过「iCloud 快捷指令链接」才能真正一键导入全部预填动作。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("只需在第一台手机建一次（2 个动作，约 20 秒）：")
                            .font(.caption.weight(.semibold))
                        Text("① 打开系统「快捷指令」点 + -> 搜索添加「截屏」")
                            .font(.caption)
                        Text("② 再搜索添加「FamilyCost · 截屏自动记账」-> 把「支付截图」参数选为上一步的「截屏」")
                            .font(.caption)
                        Text("③ 点底部「共享 -> 拷贝 iCloud 链接」贴进下方并保存，另一台手机经 NAS 同步后即可直接点按钮一键装好！")
                            .font(.caption)
                    }
                    .padding(.vertical, 2)

                    Button {
                        if let url = URL(string: "shortcuts://") {
                            openURL(url)
                        }
                    } label: {
                        Label("打开苹果「快捷指令」App", systemImage: "arrow.up.forward.app.fill")
                    }

                    TextField("粘贴 iCloud 链接（https://www.icloud.com/shortcuts/...）", text: $savedShortcutURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button("保存链接并同步给配偶手机") {
                        let trimmed = savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("https://www.icloud.com/shortcuts/") {
                            savedShortcutURL = trimmed
                            viewModel.triggerRemoteSync(reason: "同步快捷指令链接")
                            hintText = "已保存并同步给配偶，另一台手机点开此页即可一键安装！"
                        } else {
                            hintText = "链接需以 https://www.icloud.com/shortcuts/ 开头"
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.teal)
                }

                Section("截屏与 Apple Pay") {
                    Text("截屏记账：在系统设置的「辅助功能 → 触控 → 轻点背面」中选择已安装的截屏快捷指令。")
                    Text("Apple Pay：在快捷指令中添加「交易」自动化，选择支付卡和「立即运行」，绑定 FamilyCost 的 Apple Pay 动作。")
                    ShortcutsLink().shortcutsLinkStyle(.automatic)
                }

                Section("银行短信自动化") {
                    Text("① 快捷指令 -> 自动化 -> + -> 信息\n② 发件人选择手机收到短信的实际银行号码，点蓝色箭头选择「立即运行」\n③ 添加动作「FamilyCost · 银行短信/邮件无感记账」-> 选「快捷指令输入」后再点一下蓝色标签把类型改为「内容」")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }

                Section("自动化诊断") {
                    if hideAmounts {
                        Text("隐藏金额时暂不显示日志").foregroundStyle(.secondary)
                    } else if smsLogs.isEmpty {
                        Text("暂无触发记录。如果已收到招行短信但此处为空，说明系统自动化尚未触发（请确认填写了实际发件号码，并选择「立即运行」）。")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(smsLogs) { log in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(log.outcome)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(log.outcome.hasPrefix("已记账") ? Color.teal : Color.orange)
                                Text(log.rawPreview.isEmpty ? "(收到空正文：请把快捷指令输入改为“内容”)" : log.rawPreview)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 2)
                        }
                        Button("清空日志", role: .destructive) {
                            SMSDebugLogStore.clear()
                            smsLogs = []
                        }
                        .font(.caption)
                    }
                }

                Section("手动核对清单") {
                    Toggle("轻点背面两下 -> 截屏自动记账", isOn: $stepBackTapDone)
                    Toggle("银行短信 / 邮件「立即运行」无感记账", isOn: $stepSmsDone)
                    Toggle("Apple Pay 交易「立即运行」无感记账", isOn: $stepApplePayDone)
                }

                DisclosureGroup("识别引擎自检") {
                    Button {
                        runFullSelfCheck()
                    } label: {
                        Label("运行 4 项核心引擎自检", systemImage: "checkmark.shield.fill")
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
            .navigationTitle("快捷指令配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                smsLogs = SMSDebugLogStore.fetch()
            }
        }
    }

    private func runFullSelfCheck() {
        var results: [ShortcutSelfCheckResult] = []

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

        let takeawayLines = [
            OCRLine(text: "老乡鸡(软件园店)", box: CGRect(x: 0.18, y: 0.82, width: 0.60, height: 0.030)),
            OCRLine(text: "肥西老母鸡汤", box: CGRect(x: 0.10, y: 0.66, width: 0.40, height: 0.025)),
            OCRLine(text: "满减优惠 -¥11.20", box: CGRect(x: 0.10, y: 0.52, width: 0.50, height: 0.025)),
            OCRLine(text: "配送费 ¥3.00", box: CGRect(x: 0.10, y: 0.45, width: 0.40, height: 0.025)),
            OCRLine(text: "实付款", box: CGRect(x: 0.10, y: 0.34, width: 0.20, height: 0.030)),
            OCRLine(text: "¥46.80", box: CGRect(x: 0.70, y: 0.34, width: 0.22, height: 0.038))
        ]
        if let p = PaymentLayoutParser.parse(takeawayLines), p.amountCents == 4680 {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: true, detail: "抓准实付款 ¥46.80，自动备注「\(p.suggestedNote)」"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: false, detail: "非标实付款提取异常"))
        }

        let cmbSms = "您尾号8821的招行信用卡12日19:22消费人民币328.50元（山姆会员商店）。[招商银行]"
        if let p = BankTextParser.parse(content: cmbSms, sender: "95555"), p.amountCents == 32850, p.merchant == "山姆会员商店" {
            results.append(ShortcutSelfCheckResult(title: "招行 95555 短信无感解析", passed: true, detail: "识别到 \(p.merchant) ¥328.50 · \(p.paymentMethod)"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "招行 95555 短信无感解析", passed: false, detail: "招行短信解析失败"))
        }

        let sampleReceipt = ParsedBill(channel: .paperReceipt, type: .expense, amountCents: 11860, merchant: "社区果蔬生鲜店", paymentMethod: "零钱", suggestedNote: "排骨、西红柿", confidence: 0.8)
        if let resolved = try? BillResolver.resolve(sampleReceipt),
           resolved.record.ledgerId == DatabaseManager.familyLedgerID,
           resolved.record.categoryId == "groceries" {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: true, detail: "「社区果蔬生鲜店」-> 家庭账本 · 买菜日用"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: false, detail: "路由结果不符合预期"))
        }

        selfCheckResults = results
        hintText = results.allSatisfy(\.passed) ? "4 项核心识别与招行无感引擎全部验证通过" : "部分项未通过，请检查明细"
    }
}
