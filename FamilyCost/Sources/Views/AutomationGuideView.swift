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

private struct AboutFamilyCost: View {
    private static func value(_ key: String) -> String {
        guard let string = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !string.isEmpty, !string.hasPrefix("$(") else { return "未知" }
        return string
    }

    private static let version = value("CFBundleShortVersionString")
    private static let build = value("CFBundleVersion")
    static var summary: String { "\(version)（\(build)）" }
    @State private var copyID: UUID?

    var body: some View {
        List {
            Section("FamilyCost 家庭记账") {
                LabeledContent("版本号", value: Self.version)
                LabeledContent("构建号", value: Self.build)
                Button {
                    UIPasteboard.general.string = "FamilyCost \(Self.summary)"
                    copyID = UUID()
                } label: {
                    Label(copyID == nil ? "复制版本信息" : "已复制版本信息",
                          systemImage: copyID == nil ? "doc.on.doc" : "checkmark")
                }
                .task(id: copyID) {
                    guard let current = copyID else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if copyID == current { copyID = nil }
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AutomationGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_alert_amount") private var familyThreshold = 1000

    @State private var includeSyncSettings = false
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var showCSVImporter: Bool = false
    @State private var restorePlan: RestorePreview?
    @State private var exportDocument: BackupJSONDocument = BackupJSONDocument(data: Data())
    @State private var backupMessage: String?
    @State private var csvReportMessage: String?
    @State private var showShortcutWizard: Bool = false
    @State private var showAskLedger = false

    @AppStorage("fc_hide_amounts") private var hideAmounts: Bool = false
    @State private var faceIDEnabled: Bool = AppLockManager.shared.isLockEnabled
    @State private var autoNotifyEnabled: Bool = AutoNotifyPreference.isEnabled
    @State private var notifyHint: String?
    @AppStorage("fc_last_nas_success") private var lastSync = 0.0
    @AppStorage("fc_automation_status") private var lastResult = ""
    @AppStorage("fc_automation_error") private var lastFailure = false
    @AppStorage("fc16_voice_family") private var familyHandsFree = false
    @AppStorage("fc16_voice_personal") private var personalHandsFree = false
    @AppStorage("fc16_voice_suggest") private var askAI = false
    @State private var diagnosticsOnly = false
    @AppStorage("fc_last_sms") private var lastSMS = 0.0
    @AppStorage("fc_last_pay") private var lastPay = 0.0
    @AppStorage("fc_last_capture") private var lastCapture = 0.0
    @AppStorage("fc_last_pocket_notice") private var lastPocket = 0.0
    @AppStorage("shortcut_icloud_link") private var savedShortcutURL: String = "https://www.icloud.com/shortcuts/a3aedddf07dd46398c426a7e22ebbb09"
    @AppStorage("shortcut_sms_icloud_link") private var savedSMSShortcutURL: String = "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4"

    var body: some View {
        NavigationStack {
            List {
                FamilyHeader()
                LedgerAppearanceSection()
                if viewModel.scope != .personal {
                    let count = viewModel.pendingFamily(familyThreshold).count
                    if count > 0 {
                        Section {
                            NavigationLink { FamilyActivity() } label: {
                                Label("\(count) 笔大额支出待确认",systemImage:"checkmark.circle")
                            }
                        }
                    }
                    familySettings
                }

                Section {
                    Button { showAskLedger = true } label: {
                        Label("问账本", systemImage: "text.bubble").foregroundStyle(.primary)
                    }
                    NavigationLink { CategoryStudio() } label: { Label("分类与预算", systemImage: "square.grid.2x2") }
                }
                Section {
                    NavigationLink { HomePreferences() } label: { Label("记账与外观", systemImage: "paintpalette") }
                    NavigationLink { automation } label: { Label("自动记账", systemImage: "bolt") }
                    NavigationLink { privacySettings } label: { Label("隐私与提醒", systemImage: "lock.shield") }
                    NavigationLink {
                        List {
                            NavigationLink { RecentlyDeleted() } label: { Label("最近删除",systemImage:"trash") }
                            NavigationLink { SafetyCenter() } label: { Label("数据安全中心",systemImage:"checkmark.shield") }
                            NavigationLink { dataManagement } label: { Label("导入、备份与恢复",systemImage:"externaldrive") }
                        }.navigationTitle("数据管理")
                    } label: { Label("数据管理",systemImage:"externaldrive") }
                }

                Section {
                    NavigationLink { AboutFamilyCost() } label: {
                        LabeledContent {
                            Text(AboutFamilyCost.summary).monospacedDigit().foregroundStyle(.secondary)
                        } label: {
                            Label("关于", systemImage: "info.circle")
                        }
                    }
                }
            }
            .navigationTitle("我的")
            .ledgerAlert(viewModel)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showAskLedger) { AskLedger(initial: "") }
            .sheet(isPresented: $showShortcutWizard) {
                OneTapShortcutSetupSheet(savedShortcutURL: $savedShortcutURL, savedSMSShortcutURL: $savedSMSShortcutURL, diagnosticsOnly:diagnosticsOnly)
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
                        csvReportMessage = "\(report.sourceName)共 \(report.totalRows) 笔，跳过重复 \(report.skippedDuplicates) 笔。\n新增 \(report.importedCount) 笔，其中 \(report.reviewCount) 笔待确认。"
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

    private var familySettings: some View {
        let config = viewModel.remoteConfig
        let cloud = config.syncMode.usesNAS && config.isConfigured
        let pending = cloud && viewModel.pendingUploads > 0
        let retry = pending || (cloud && !viewModel.remoteConnected && lastSync > 0)
        let status = config.syncMode == .offline ? "仅本机" : pending ? "\(viewModel.pendingUploads) 笔待同步" :
            viewModel.remoteConnected ? "已连接" : cloud && lastSync == 0 ? "等待首次同步" : "未连接"
        return Section {
            NavigationLink { CloudSyncSettingsView() } label: {
                LabeledContent { if retry { Text(status).font(.subheadline) } } label: {
                    Label("家庭同步", systemImage:viewModel.remoteConnected ? "icloud" : "icloud.slash")
                }
            }
            if retry {
                Button("重新同步") { viewModel.triggerRemoteSync(reason:"手动重试") }
            }
        }
    }

    private func setup(_ diagnostics:Bool) {
        diagnosticsOnly = diagnostics
        showShortcutWizard = true
    }

    private var automation: some View {
        let latest = max(lastSMS,lastPay,lastCapture,lastPocket)
        return List {
            Section("最近处理") {
                if lastFailure {
                    Button { setup(true) } label: {
                        Label(lastResult + "，查看诊断", systemImage:"exclamationmark.circle")
                    }
                } else if latest > 0 {
                    let source = latest == lastPocket ? "小荷包通知" :
                        latest == lastPay ? "Apple Pay" : latest == lastSMS ? "银行短信" : "支付截图"
                    activity(lastResult.isEmpty ? source + " · 已处理" : lastResult, latest)
                } else {
                    Text("暂无处理记录").foregroundStyle(.secondary)
                }
            }
            Section {
                Button { setup(false) } label: { Label("设置记账方式",systemImage:"square.on.square") }
                NavigationLink { rulesList } label: { Label("商户规则", systemImage:"list.bullet") }
                NavigationLink { ClassificationSettings() } label: { Label("智能分类",systemImage:"tag") }
                NavigationLink {
                    Form {
                        Section {
                            if viewModel.scope != .personal { Toggle("自动记入家庭账本",isOn:$familyHandsFree) }
                            if viewModel.scope != .family { Toggle("自动记入我的账本",isOn:$personalHandsFree) }
                        } footer: { Text("只在单一账本中生效。说完后可在倒计时结束前暂停核对，家庭账单会同步给家人。") }
                        Section {
                            Toggle("请千问建议分类",isOn:$askAI).disabled(!RemoteAIClassifier.isEnabled && !askAI)
                        } footer: {
                            Text("需先开启智能分类。未识别的支出事项会经家庭服务器发送给通义千问，可能消耗百炼额度。")
                        }
                    }.navigationTitle("语音记账")
                } label: { Label("语音记账",systemImage:"waveform") }
            }
            Section {
                Button { setup(true) } label: { Label("处理记录与诊断",systemImage:"stethoscope") }
            }
        }.navigationTitle("自动记账")
    }

    private func activity(_ name: String, _ timestamp: Double) -> some View {
        LabeledContent(name) {
            if timestamp > 0 {
                Text(Date(timeIntervalSince1970: timestamp), format: .dateTime.month().day().hour().minute())
                    .monospacedDigit()
            } else {
                Text("暂无记录")
            }
        }
        .font(.subheadline)
    }

    private var privacySettings: some View {
        Form {
            Section {
                Toggle("面容 ID 解锁", isOn: $faceIDEnabled)
                    .onChange(of: faceIDEnabled) { _, newValue in
                        AppLockManager.shared.isLockEnabled = newValue
                    }
                Toggle("隐藏金额", isOn: $hideAmounts)
            }

            Section {
                Toggle("自动记账通知", isOn: $autoNotifyEnabled)
                    .onChange(of: autoNotifyEnabled) { _, newValue in
                        AutoNotifyPreference.requestPermissionAndEnable(newValue) { granted in
                            autoNotifyEnabled = granted
                            notifyHint = newValue && !granted ? "请在系统「设置」的「通知」中允许 FamilyCost 发送通知。" : nil
                        }
                    }
            } footer: {
                if let notifyHint { Text(notifyHint) }
                Text("短信或 Apple Pay 入账后发送通知。开启应用锁或隐藏金额时只显示交易类型。")
            }
        }
        .navigationTitle("隐私与提醒")
    }

    private var filteredRules: [MerchantRule] {
        viewModel.merchantRules.filter { viewModel.scope.matches(family:$0.defaultLedgerId == DatabaseManager.familyLedgerID) }
    }
    private var rulesList: some View {
        List {
            if filteredRules.isEmpty {
                ContentUnavailableView("还没有商户规则", systemImage: "tag",
                                       description: Text("编辑支出时，打开「下次优先使用这个商户的分类和账本」。"))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(filteredRules) { rule in
                    LabeledContent(rule.merchantKey) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(BillCategory.find(rule.categoryId).name)
                            Text(rule.defaultLedgerId == DatabaseManager.familyLedgerID ? "家庭" : "个人")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("商户规则")
    }

    private var dataManagement: some View {
        List {
            Section {
                Button { showCSVImporter = true } label: {
                    Label("导入 CSV 账单", systemImage: "doc.text")
                }
                if let csvReportMessage { Text(csvReportMessage).font(.subheadline) }
            } header: {
                Text("微信与支付宝")
            } footer: {
                Text("相同订单会跳过。疑似重复或转账信息不全的账单暂不计入余额。")
                Text("按北京时间读取，支持 GBK 和 UTF-8。")
            }

            Section("账本备份") {
                Toggle("导入和导出时包含同步配置", isOn: $includeSyncSettings)
                if includeSyncSettings {
                    Label("备份会以明文保存同步口令和密钥。请妥善保管，只恢复自己的备份。", systemImage: "exclamationmark.triangle")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("只备份账本数据，恢复时保留本机同步设置。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    if let data = try? DatabaseManager.shared.exportFullBackupData(includeSyncSettings: includeSyncSettings) {
                        exportDocument = BackupJSONDocument(data: data)
                        showExporter = true
                    } else {
                        backupMessage = "生成备份失败"
                    }
                } label: {
                    Label("导出 JSON 到「文件」", systemImage: "square.and.arrow.up")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("选择备份并预览差异", systemImage: "square.and.arrow.down")
                }

                if let msg = backupMessage { Text(msg).font(.subheadline) }
            }

        }
        .navigationTitle("导入、备份与恢复")
    }
}

private struct ClassificationSettings: View {
    @State private var aiEnabled = RemoteAIClassifier.isEnabled


    var body: some View {
        Form {
            Section {
                Toggle("通义千问自动分类", isOn: $aiEnabled)
                    .onChange(of: aiEnabled) { _, newValue in
                        RemoteAIClassifier.isEnabled = newValue
                    }
                Text("先在本机记账。遇到未分类的陌生商户，家庭服务器会把商户名和支付渠道发给通义千问。分类和测试都可能消耗百炼额度。")
                    .font(.footnote).foregroundStyle(.secondary)

            } header: {
                Text("陌生商户")
            }

        }
        .navigationTitle("智能分类")
    }
}

// MARK: - Family sync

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
    @AppStorage("fc_last_nas_success") private var lastSync = 0.0

    var body: some View {
        Form {
            Section {
                Picker("同步方式", selection: $syncMode) {
                    ForEach(SyncTransportMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                LabeledContent("家庭昵称") {
                    TextField("昵称", text: $nameInput).multilineTextAlignment(.trailing)
                }
            } footer: {
                if syncMode == .offline {
                    Text("仅本机模式下，账本只保存在这台设备。切换同步方式并保存后才会连接家人。")
                } else if syncMode != viewModel.remoteConfig.syncMode {
                    Text("保存后使用新的同步方式。")
                } else {
                    Text(viewModel.remoteStatusText)
                }
            }

            if syncMode != .offline && syncMode == viewModel.remoteConfig.syncMode {
                Section {
                    Button("立即同步") { viewModel.triggerRemoteSync(reason:"手动同步") }
                    if syncMode.usesNAS && lastSync > 0 {
                        LabeledContent("上次云同步",value:Date(timeIntervalSince1970:lastSync).formatted(date:.abbreviated,time:.shortened))
                    }
                }
            }
            if syncMode.usesLocalWifi {
                Section {
                    Button("搜索附近的家人") {
                        MultipeerSyncManager.shared.restartDiscovery()
                    }.disabled(!viewModel.remoteConfig.syncMode.usesLocalWifi)
                } footer: {
                    Text("连入同一 Wi-Fi，或打开蓝牙并靠近。家庭账本、共享账户和存钱罐会在设备间加密同步，无需 NAS 或公网。")
                }
            }

            if syncMode.usesNAS {
                Text("使用旧口令会合并原有家庭数据。如需空白账本，请生成新口令。")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("服务器与家庭口令", isExpanded: $expanded) {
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
                        LabeledContent(provider == .supabase ? "Supabase 地址" : "NAS 地址", value: endpointURL.isEmpty ? "未填写" : "••••••••")
                        LabeledContent("API Key", value: apiKey.isEmpty ? "未填写" : "••••••••")
                        LabeledContent("家庭口令", value: familyCode.isEmpty ? "未填写" : "••••••••")
                    }

                    Toggle("显示明文并编辑", isOn: $revealSecrets)
                    Button("生成随机口令") {
                        familyCode = RemoteCloudSyncManager.generateFamilyCode()
                        revealSecrets = true
                    }
                    if !familyCode.isEmpty {
                        Button(copiedHint ? "已复制口令" : "复制家庭口令") {
                            UIPasteboard.general.string = familyCode
                            copiedHint = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedHint = false
                            }
                        }
                    }
                    Text("家庭口令只分享给共同记账的家人。").font(.footnote).foregroundStyle(.secondary)
                }

            }
        }
        .navigationTitle("家庭同步")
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

// MARK: - Shortcuts

private struct OneTapShortcutSetupSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Binding var savedShortcutURL: String
    @Binding var savedSMSShortcutURL: String
    let diagnosticsOnly: Bool
    @State private var aiTestStatus: String?
    @State private var testing = false
    @State private var success = false

    @AppStorage("step_backtap_done") private var stepBackTapDone = false
    @AppStorage("step_sms_done") private var stepSmsDone = false
    @AppStorage("step_applepay_done") private var stepApplePayDone = false

    @State private var selfCheckResults: [ShortcutSelfCheckResult] = []
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @State private var smsLogs: [SMSDebugLogEntry] = []
    @State private var linkFeedback: String?
    @State private var hintText: String?

    private var hasValidIcloudLink: Bool {
        savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("https://www.icloud.com/shortcuts/")
    }

    var body: some View {
        NavigationStack {
            List {
                if diagnosticsOnly {
                    Section("上次处理时间") {
                        ForEach(["小荷包通知","银行短信","Apple Pay","支付截图"],id: \.self) { name in
                            let key = name == "小荷包通知" ? "fc_last_pocket_notice" :
                                name == "银行短信" ? "fc_last_sms" : name == "Apple Pay" ? "fc_last_pay" : "fc_last_capture"
                            let date = UserDefaults.standard.double(forKey:key)
                            LabeledContent(name, value: date > 0 ? Date(timeIntervalSince1970:date).formatted(date:.abbreviated,time:.shortened) : "暂无记录")
                        }
                    }
                    diagnostics
                    Section("智能分类") {
                        Text("测试会发送示例商户和渠道，可能消耗百炼额度。").font(.footnote).foregroundStyle(.secondary)
                Button("用「途虎养车」测试分类") {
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
                .disabled(testing || !RemoteAIClassifier.isEnabled)
                if let aiTestStatus {
                    Text(aiTestStatus)
                        .font(.footnote)
                        .foregroundStyle(success ? Color.teal : Color.secondary)
                }
                    }
                } else {
                if hasValidIcloudLink {
                    Section("添加快捷指令") {
                        Button {
                            if let url = URL(string: savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                openURL(url)
                            }
                        } label: {
                            Label("截屏自动记账", systemImage: "viewfinder")
                        }

                        Button {
                            let target = savedSMSShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let url = URL(string: target.hasPrefix("https://") ? target : "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4") {
                                openURL(url)
                            }
                        } label: {
                            Label("银行短信自动记账", systemImage: "message")
                        }
                    }
                }

                Section {
                    DisclosureGroup("轻点背面截屏") {
                        Text("单笔截屏默认记入家庭账本，消费优先使用「日常消费」。仅本机模式记入个人账本。").font(.subheadline)
                        Text("打开系统「设置」中的「辅助功能」，进入「触控」和「轻点背面」。为「轻点两下」选择已添加的截屏快捷指令。")
                            .font(.subheadline)
                    }
                    DisclosureGroup("支付宝小荷包通知") {
                        Group {
                            Text("在支持通知触发的快捷指令中，选择收到「支付宝」通知，筛选标题包含「资金变动」。如有运行选项，选「立即运行」。")
                            Text("添加 FamilyCost 的「小荷包通知待核对」。把「通知标题」和「通知正文」分别绑定到这条通知的「标题」和「正文」，无需添加“如果”。")
                            Text("开启家庭同步后，家人都能在「账单」首页核对转入、转出通知。确认后才入账，账单会显示核对人。")
                        }.font(.subheadline)
                    }
                    DisclosureGroup("银行短信或邮件") {
                        Text("在「快捷指令」中新建「信息」或「电子邮件」自动化。选择实际发件号码或邮箱，并选「立即运行」。").font(.subheadline)
                        Text("添加 FamilyCost 的「银行短信/邮件无感记账」。选择「快捷指令输入」，轻点蓝色标签，将输入改为「内容」。").font(.subheadline)
                    }
                    DisclosureGroup("Apple Pay 交易") {
                        Text("在「快捷指令」中新建「交易」自动化，选择支付卡和「立即运行」。添加 FamilyCost 的「交易自动记账」，关联交易金额、商户名称和卡片名称。")
                            .font(.subheadline)
                    }
                    ShortcutsLink().shortcutsLinkStyle(.automatic)
                } header: {
                    Text("设置触发方式")
                }

                Section {
                    DisclosureGroup("手动核对清单") {
                        Toggle("轻点两下背面截屏", isOn: $stepBackTapDone)
                        Toggle("银行短信或邮件立即运行", isOn: $stepSmsDone)
                        Toggle("Apple Pay 交易立即运行", isOn: $stepApplePayDone)
                    }
                    customShortcut
                }
                }
            }
            .navigationTitle(diagnosticsOnly ? "处理记录与诊断" : "设置记账方式")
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

    private var customShortcut: some View {
        DisclosureGroup("自定义截屏快捷指令") {
            Text("FamilyCost 无法直接修改系统快捷指令。可在一台设备上创建后，用 iCloud 链接分享给家人。")
            Text("新建快捷指令，依次添加「截屏」和 FamilyCost 的「截屏自动记账」，将「支付截图」设为上一步的截屏。")
            Text("在「共享」中选择「拷贝 iCloud 链接」，粘贴到下方。")
            Button {
                if let url = URL(string: "shortcuts://") {
                    openURL(url)
                }
            } label: {
                Label("打开「快捷指令」", systemImage: "arrow.up.forward.app")
            }

            TextField("粘贴 iCloud 快捷指令链接", text: $savedShortcutURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)

            Button("保存并同步链接") {
                let trimmed = savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("https://www.icloud.com/shortcuts/") {
                    savedShortcutURL = trimmed
                    viewModel.triggerRemoteSync(reason: "同步快捷指令链接")
                    linkFeedback = "已保存。家庭同步后，家人可以在这里添加快捷指令。"
                } else {
                    linkFeedback = "链接需以 https://www.icloud.com/shortcuts/ 开头"
                }
            }
            if let linkFeedback { Text(linkFeedback).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var diagnostics: some View {
        Section("诊断") {
            DisclosureGroup("短信、邮件与 Apple Pay 记录") {
                if hideAmounts {
                    Text("隐藏金额时暂不显示日志").foregroundStyle(.secondary)
                } else if smsLogs.isEmpty {
                    Text("还没有触发记录。若已收到短信，请核对发件号码和「立即运行」选项。")
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                } else {
                    ForEach(smsLogs) { log in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Date(timeIntervalSince1970: Double(log.timestamp)), format: .dateTime.month().day().hour().minute())
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(log.outcome.replacingOccurrences(of: " -> ", with: " → "))
                                .font(.subheadline.weight(.medium))
                            Text(log.rawPreview.isEmpty ? "未收到正文，请将快捷指令输入改为「内容」。" : log.rawPreview)
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                    Button("清空日志", role: .destructive) {
                        SMSDebugLogStore.clear()
                        smsLogs = []
                    }
                    .font(.subheadline)
                }
            }

            DisclosureGroup("识别自检") {
                Button("运行 4 个示例") { runFullSelfCheck() }
                if let hintText { Text(hintText).font(.subheadline) }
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
            results.append(ShortcutSelfCheckResult(title: "支付截图", passed: true, detail: "识别到 \(p.merchant) ¥328.50（\(p.paymentMethod)）"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "支付截图", passed: false, detail: "未能正确解析标准支付页"))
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
            results.append(ShortcutSelfCheckResult(title: "外卖订单", passed: true, detail: "实际付款 ¥46.80，自动备注「\(p.suggestedNote)」"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "外卖订单", passed: false, detail: "未识别出实际付款金额"))
        }

        let cmbSms = "您尾号8821的招行信用卡12日19:22消费人民币328.50元（山姆会员商店）。[招商银行]"
        if let p = BankTextParser.parse(content: cmbSms, sender: "95555"), p.amountCents == 32850, p.merchant == "山姆会员商店" {
            results.append(ShortcutSelfCheckResult(title: "招商银行短信", passed: true, detail: "识别到 \(p.merchant) ¥328.50 · \(p.paymentMethod)"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "招商银行短信", passed: false, detail: "招行短信解析失败"))
        }

        let sampleReceipt = ParsedBill(channel: .paperReceipt, type: .expense, amountCents: 11860, merchant: "社区果蔬生鲜店", paymentMethod: "零钱", suggestedNote: "排骨、西红柿", confidence: 0.8)
        if let resolved = try? BillResolver.resolve(sampleReceipt),
           resolved.record.ledgerId == DatabaseManager.familyLedgerID,
           resolved.record.categoryId == "groceries" {
            results.append(ShortcutSelfCheckResult(title: "商户分类与账本", passed: true, detail: "「社区果蔬生鲜店」记入家庭账本的「买菜日用」"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "商户分类与账本", passed: false, detail: "账本或分类与预期不符"))
        }

        selfCheckResults = results
        hintText = results.allSatisfy(\.passed) ? "4 个示例均已通过" : "部分示例未通过，详见下方"
    }
}
